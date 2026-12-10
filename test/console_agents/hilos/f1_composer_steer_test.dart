// F1 (mock v2/01-compositor-steer, v8-1, v8-2): one box with the recipient's
// mark; while the agent works a message steers it (`when: now`) unless the
// owner chose «Cola» in Settings, where it waits over the box with «→ Steer»
// and ✕ and goes (`when: after`) when the turn ends.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_busy_input.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_composer.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_composer_parts.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/tokens.dart' show HermesChrome;
import 'package:hermes_android/core/screens/settings_screen.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/settings/settings_sections.dart';
import 'package:hermes_android/core/widgets/chat/console_composer.dart'
    show ConsoleSendButton;
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/nav_harness.dart';
import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

const _claude = 'cas_C0deAAAAAAAAAAAAAAAAAA';
const _codex = 'cas_Rev1ewAAAAAAAAAAAAAAAA';

Work _work({String? busy = _claude, String steer = 'native'}) {
  final raw = FakeConsoleAgentsServer.resultOf('work.get')['work'] as Map;
  final json = FakeConsoleAgentsServer.copy(raw.cast<String, dynamic>());
  for (final agent in (json['agents'] as List).cast<Map<String, dynamic>>()) {
    agent['turn'] = agent['session'] == busy ? 'running' : 'idle';
    agent['steer'] = steer;
  }
  return Work.fromJson(json)!;
}

typedef _Sent = ({String text, String session, bool now});

Finder get _field => find.descendant(
  of: find.byKey(const ValueKey('work-composer-box')),
  matching: find.byType(EditableText),
);

Future<WorkFeed> _open(
  WidgetTester tester, {
  required ValueNotifier<Work> work,
  required List<_Sent> sent,
  String? fixed,
  ValueNotifier<bool>? shown,
  bool Function(String text)? fails,
}) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final env = FakeWork();
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  addTearDown(feed.release);
  final visible = shown ?? ValueNotifier(true);
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: ValueListenableBuilder<bool>(
            valueListenable: visible,
            builder: (context, on, _) => !on
                ? const SizedBox()
                : ValueListenableBuilder<Work>(
                    valueListenable: work,
                    builder: (context, work, _) => WorkComposer(
                      work: work,
                      feed: feed,
                      fixedTarget: fixed,
                      onSend:
                          (
                            text, {
                            required session,
                            required now,
                            attachments,
                          }) async {
                            if (fails?.call(text) ?? false) {
                              throw StateError('sin red');
                            }
                            sent.add((text: text, session: session, now: now));
                            return WorkDelivery.now;
                          },
                      onBot: (_, _) async {},
                    ),
                  ),
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  return feed;
}

Future<void> _write(WidgetTester tester, String text) async {
  await tester.enterText(_field, text);
  // Writing opens the box's lower row: send sits there once it is open.
  await settle(tester);
  await tester.tap(find.byType(ConsoleSendButton));
  await settle(tester);
}

Future<void> _queueMode() async {
  SharedPreferences.setMockInitialValues({
    WorkBusyInputPrefs.key: WorkBusyInput.queue.name,
  });
  WorkBusyInputPrefs.debugReset();
  await WorkBusyInputPrefs.shared.ready;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    WorkBusyInputPrefs.debugReset();
  });
  tearDown(WorkBusyInputPrefs.debugReset);

  testWidgets('while the agent works, ↑ steers it (now: true)', (tester) async {
    final sent = <_Sent>[];
    await _open(tester, work: ValueNotifier(_work()), sent: sent);
    expect(find.text('Guiar a Claude Code…'), findsOneWidget);
    await _write(tester, 'Usa los tokens del tema, no hex');
    expect(sent.single, (
      text: 'Usa los tokens del tema, no hex',
      session: _claude,
      now: true,
    ));
    expect(find.byType(WorkQueuedStrip), findsNothing);
    await endWork(tester);
  });

  testWidgets('a stopped agent: «Escribe a …» and it goes now', (tester) async {
    final sent = <_Sent>[];
    await _open(
      tester,
      work: ValueNotifier(_work(busy: null)),
      sent: sent,
      fixed: _claude,
    );
    expect(find.text('Escribe a Claude Code…'), findsOneWidget);
    await _write(tester, 'Sigue');
    expect(sent.single.now, isTrue);
    await endWork(tester);
  });

  testWidgets('no «Corregir ahora | Al terminar», no «Para …», no long '
      'press', (tester) async {
    final sent = <_Sent>[];
    await _open(tester, work: ValueNotifier(_work()), sent: sent);
    await tester.enterText(_field, 'algo');
    await tester.pump();
    expect(find.text('Corregir ahora'), findsNothing);
    expect(find.text('Al terminar'), findsNothing);
    expect(find.byKey(const ValueKey('work-when')), findsNothing);
    expect(find.textContaining('Para '), findsNothing);
    expect(find.byKey(const ValueKey('work-target')), findsNothing);
    final send = tester.widget<ConsoleSendButton>(
      find.byType(ConsoleSendButton),
    );
    expect(send.sendLabel, isNull);
    // No long press (v30): it sends nothing.
    await tester.longPress(find.byType(ConsoleSendButton));
    await tester.pump();
    expect(sent, isEmpty);
    await endWork(tester);
  });

  testWidgets('the recipient is its mark by the box; the chevron opens the '
      'list', (tester) async {
    await _open(tester, work: ValueNotifier(_work()), sent: []);
    await tester.tap(_field);
    await settle(tester);
    final chip = find.byKey(const ValueKey('work-recipient'));
    expect(
      find.descendant(
        of: chip,
        matching: find.byKey(const ValueKey('agent-mark-claude')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: chip,
        matching: find.byKey(const ValueKey('work-recipient-chevron')),
      ),
      findsOneWidget,
    );
    // In the box's lower row, under the text, beside «+» and ↑.
    final row = tester.getRect(
      find.byKey(const ValueKey('composer-control-row')),
    );
    final mark = tester.getRect(chip);
    expect(mark.top, greaterThanOrEqualTo(row.top - 1));
    expect(mark.bottom, lessThanOrEqualTo(row.bottom + 1));
    expect(
      mark.top,
      greaterThanOrEqualTo(
        tester.getRect(find.byKey(const ValueKey('composer-input-row'))).bottom,
      ),
    );
    expect(tester.getSize(chip).height, greaterThanOrEqualTo(48));
    await tester.tap(chip);
    await settle(tester);
    expect(find.byKey(const ValueKey('work-targets')), findsOneWidget);
    expect(find.text('Trabajando ahora'), findsOneWidget);
    expect(find.text('Dirige el hilo'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('work-target-$_codex')));
    await settle(tester);
    // The sheet took the focus: the recipient is drawn again under the text
    // on the next tap.
    await tester.tap(_field);
    await settle(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('composer-control-row')),
        matching: find.byWidgetPredicate(
          (w) => w is WorkRecipientChip && w.name == 'Codex',
        ),
      ),
      findsOneWidget,
      reason: 'the chosen one is the recipient',
    );
    expect(find.text('Escribe a Codex…'), findsOneWidget);
    await endWork(tester);
  });

  testWidgets('at rest the box is one thin line without the mark; writing '
      'opens it under the text', (tester) async {
    await _open(tester, work: ValueNotifier(_work()), sent: []);
    expect(find.byKey(const ValueKey('work-recipient')), findsNothing);
    final box = find.byKey(const ValueKey('work-composer-box'));
    expect(
      tester
          .getSize(
            find.descendant(
              of: box,
              matching: find.byKey(const ValueKey('composer-input-row')),
            ),
          )
          .height,
      lessThanOrEqualTo(48),
    );
    await tester.tap(_field);
    await settle(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('composer-control-row')),
        matching: find.byKey(const ValueKey('work-recipient')),
      ),
      findsOneWidget,
    );
    await endWork(tester);
  });

  testWidgets('an agent\'s own chat: no logo in the box, the hint names '
      'it', (tester) async {
    await _open(tester, work: ValueNotifier(_work()), sent: [], fixed: _claude);
    final box = find.byKey(const ValueKey('work-composer-box'));
    Finder inBox(Finder f) => find.descendant(of: box, matching: f);
    final faces = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('agent-mark-'),
    );
    expect(find.text('Guiar a Claude Code…'), findsOneWidget);
    expect(inBox(faces), findsNothing);
    // Writing: the box grows on its own line, still no face and no
    // recipient chip (nobody else to pick).
    await tester.enterText(_field, 'Sigue con los tests');
    await settle(tester);
    expect(find.byType(ConsoleSendButton), findsOneWidget);
    expect(inBox(find.byType(WorkRecipientChip)), findsNothing);
    expect(inBox(faces), findsNothing);
    expect(find.byKey(const ValueKey('work-recipient-chevron')), findsNothing);
    expect(find.text('Guiar a Claude Code…'), findsOneWidget);
    await endWork(tester);
  });

  testWidgets('the box wears the chat composer\'s material: no veil of its '
      'own and no blur outside the chat\'s foot strip', (tester) async {
    await _open(tester, work: ValueNotifier(_work()), sent: [], fixed: _claude);
    final box = find.byKey(const ValueKey('work-composer-box'));
    final surface = tester.widget<AnimatedContainer>(
      find.descendant(
        of: box,
        matching: find.byKey(const ValueKey('hermes-composer-visible-surface')),
      ),
    );
    final colors = Theme.of(tester.element(box)).hermes;
    // The same HermesComposerSurface as the chat: opaque chrome, as the
    // chat's own foot strip (untoned) gives its composer.
    expect(
      (surface.decoration! as BoxDecoration).color,
      HermesChrome.of(colors).opaque,
    );
    expect(
      find.descendant(of: box, matching: find.byType(BackdropFilter)),
      findsNothing,
    );
    await endWork(tester);
  });

  group('«Cola» mode', () {
    testWidgets('↑ keeps it over the box with «→ Steer» and ✕', (tester) async {
      await _queueMode();
      final sent = <_Sent>[];
      await _open(tester, work: ValueNotifier(_work()), sent: sent);
      expect(find.text('Poner en cola para Claude Code…'), findsOneWidget);
      await _write(tester, 'Usa los tokens del tema, no hex');
      expect(sent, isEmpty);
      expect(find.byType(WorkQueuedStrip), findsOneWidget);
      expect(find.text('En cola'), findsOneWidget);
      expect(find.text('Usa los tokens del tema, no hex'), findsOneWidget);
      expect(find.byKey(const ValueKey('work-queued-steer')), findsOneWidget);
      expect(find.byKey(const ValueKey('work-queued-remove')), findsOneWidget);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await endWork(tester);
    });

    testWidgets('«→ Steer» sends it now (now: true)', (tester) async {
      await _queueMode();
      final sent = <_Sent>[];
      await _open(tester, work: ValueNotifier(_work()), sent: sent);
      await _write(tester, 'Usa los tokens del tema, no hex');
      await tester.tap(find.byKey(const ValueKey('work-queued-steer')));
      await settle(tester);
      expect(sent.single, (
        text: 'Usa los tokens del tema, no hex',
        session: _claude,
        now: true,
      ));
      expect(find.byType(WorkQueuedStrip), findsNothing);
      await endWork(tester);
    });

    testWidgets('✕ drops it: nothing goes, not even when the turn ends', (
      tester,
    ) async {
      await _queueMode();
      final sent = <_Sent>[];
      final work = ValueNotifier(_work());
      await _open(tester, work: work, sent: sent);
      await _write(tester, 'Mejor no');
      await tester.tap(find.byKey(const ValueKey('work-queued-remove')));
      await settle(tester);
      expect(find.byType(WorkQueuedStrip), findsNothing);
      work.value = _work(busy: null);
      await settle(tester);
      expect(sent, isEmpty);
      await endWork(tester);
    });

    testWidgets('it goes on its own when the turn ends (now: false)', (
      tester,
    ) async {
      await _queueMode();
      final sent = <_Sent>[];
      final work = ValueNotifier(_work());
      await _open(tester, work: work, sent: sent);
      await _write(tester, 'Después, los tests');
      expect(sent, isEmpty);
      work.value = _work(busy: null);
      await settle(tester);
      expect(sent.single, (
        text: 'Después, los tests',
        session: _claude,
        now: false,
      ));
      expect(find.byType(WorkQueuedStrip), findsNothing);
      await endWork(tester);
    });

    testWidgets('a box that closes hands it to the plugin\'s queue', (
      tester,
    ) async {
      await _queueMode();
      final sent = <_Sent>[];
      final shown = ValueNotifier(true);
      await _open(
        tester,
        work: ValueNotifier(_work()),
        sent: sent,
        shown: shown,
      );
      await _write(tester, 'No lo pierdas');
      shown.value = false;
      await settle(tester);
      expect(sent.single, (
        text: 'No lo pierdas',
        session: _claude,
        now: false,
      ));
      await endWork(tester);
    });
  });

  testWidgets('an agent that takes no steer: it goes to the plugin\'s own '
      'queue at once (now: false), with a notice; nothing waits on the phone '
      '(review v2)', (tester) async {
    final sent = <_Sent>[];
    await _open(
      tester,
      work: ValueNotifier(_work(steer: 'after_only')),
      sent: sent,
    );
    expect(find.text('Poner en cola para Claude Code…'), findsOneWidget);
    await _write(tester, 'Cuando acabes');
    expect(sent.single, (text: 'Cuando acabes', session: _claude, now: false));
    expect(find.byType(WorkQueuedStrip), findsNothing);
    expect(
      find.text('Claude Code no admite steer: va en cola.'),
      findsOneWidget,
    );
    await endWork(tester);
  });

  testWidgets('the app going to the background hands what waits to the '
      'plugin, in order (review v2)', (tester) async {
    await _queueMode();
    final sent = <_Sent>[];
    await _open(tester, work: ValueNotifier(_work()), sent: sent);
    await _write(tester, 'Primero');
    await _write(tester, 'Segundo');
    expect(sent, isEmpty);
    expect(find.byType(WorkQueuedStrip), findsNWidgets(2));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await settle(tester);
    expect(sent.map((m) => (m.text, m.now)), [
      ('Primero', false),
      ('Segundo', false),
    ]);
    // No frames while paused: back in front, nothing waits over the box.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(find.byType(WorkQueuedStrip), findsNothing);
    await endWork(tester);
  });

  testWidgets('a hand-over that fails keeps that message and the ones after '
      'it over the box, in order (review v2)', (tester) async {
    await _queueMode();
    final sent = <_Sent>[];
    await _open(
      tester,
      work: ValueNotifier(_work()),
      sent: sent,
      fails: (text) => text == 'Segundo',
    );
    await _write(tester, 'Primero');
    await _write(tester, 'Segundo');
    await _write(tester, 'Tercero');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await settle(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(sent.map((m) => m.text), ['Primero']);
    final strips = tester
        .widgetList<WorkQueuedStrip>(find.byType(WorkQueuedStrip))
        .map((w) => w.text)
        .toList();
    expect(strips, ['Segundo', 'Tercero']);
    // Each can be sent again from its strip.
    expect(find.byKey(const ValueKey('work-queued-steer')), findsNWidgets(2));
    await endWork(tester);
  });

  testWidgets('«Cola» also holds while the agent waits on a permission', (
    tester,
  ) async {
    await _queueMode();
    final sent = <_Sent>[];
    final raw = FakeConsoleAgentsServer.resultOf('work.get')['work'] as Map;
    final json = FakeConsoleAgentsServer.copy(raw.cast<String, dynamic>());
    for (final agent in (json['agents'] as List).cast<Map<String, dynamic>>()) {
      agent['turn'] = agent['session'] == _claude ? 'waiting' : 'idle';
      agent['steer'] = 'native';
    }
    await _open(
      tester,
      work: ValueNotifier(Work.fromJson(json)!),
      sent: sent,
      fixed: _claude,
    );
    await _write(tester, 'Luego');
    expect(sent, isEmpty);
    expect(find.byType(WorkQueuedStrip), findsOneWidget);
    await endWork(tester);
  });

  group('the setting', () {
    test('steer by default; a saved «Cola» is read back', () async {
      expect(WorkBusyInputPrefs.shared.mode, WorkBusyInput.steer);
      await WorkBusyInputPrefs.shared.ready;
      expect(WorkBusyInputPrefs.shared.mode, WorkBusyInput.steer);
      await _queueMode();
      expect(WorkBusyInputPrefs.shared.mode, WorkBusyInput.queue);
    });

    testWidgets('Settings → «Chat y hilos»: «Cola» is saved and survives', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final manager = await navManager();
      WorkBusyInputPrefs.debugReset();
      await tester.pumpWidget(
        navApp(
          SettingsSectionScreen(
            section: SettingsSection.chat,
            connection: navConnection(),
            connManager: manager,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Chat y hilos'), findsOneWidget);
      expect(
        find.text('Al escribir mientras el agente trabaja'),
        findsOneWidget,
      );
      expect(find.textContaining('Steer: el agente lee'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('work-busy-input-queue')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(WorkBusyInputPrefs.key), 'queue');
      // A fresh read (the next launch) keeps it.
      WorkBusyInputPrefs.debugReset();
      await WorkBusyInputPrefs.shared.ready;
      expect(WorkBusyInputPrefs.shared.mode, WorkBusyInput.queue);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    });
  });
}
