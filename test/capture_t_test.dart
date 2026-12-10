// Family T, capture only (no assertions): the «Agentes» sheet, the pill above
// the box with and without agents at work, the permission pill, the chat's
// line where the profile delegated and an agent's chat header; 412×915 and
// the Fold upright (770×1020, estimated), dark or light.
// SEGUNDO_NIVEL_DIR=<dir> writes PNG; SEGUNDO_NIVEL_THEME=light.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_chat.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_rows.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'console_agents/hilos/t_agents_scenario.dart';
import 'console_agents/support/hilos_redesign_support.dart';
import 'console_agents/support/work_fake_client.dart';

final _dir = Platform.environment['SEGUNDO_NIVEL_DIR'];
final _light = Platform.environment['SEGUNDO_NIVEL_THEME'] == 'light';
final _key = GlobalKey();

const _sizes = {'412': Size(412, 915), 'fold': Size(770, 1020)};

Widget _frame(Widget home) => RepaintBoundary(
  key: _key,
  child: workApp(home, theme: _light ? AppTheme.hermesRedLight : null),
);

void _view(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_dir == null) return;
  await tester.pump(const Duration(milliseconds: 400));
  await tester.runAsync(() async {
    final boundary =
        _key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_dir/${_light ? 'claro' : 'oscuro'}/$name.png')
      ..createSync(recursive: true);
    file.writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// What the chat puts where the profile delegated.
Widget _delegated(SavedConnection connection, FakeWork env, List<String> ids) =>
    WorkChatAgentLine(connection: connection, hub: env.hub, workIds: ids);

/// A profile's chat in miniature: its two rows, what it puts where it
/// delegated, the band and a box.
Future<FakeWork> _chat(
  WidgetTester tester,
  List<Map<String, dynamic>> works, {
  List<Map<String, dynamic>> needs = const [],
}) async {
  final env = FakeWork();
  serve(env, works, needs: needs);
  final turns = ValueNotifier(0);
  addTearDown(turns.dispose);
  await tester.pumpWidget(const SizedBox());
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  addTearDown(feed.release);
  await settle(tester);
  await tester.pumpWidget(
    _frame(
      Builder(
        builder: (context) {
          final colors = Theme.of(context).hermes;
          return Scaffold(
            body: SafeArea(
              child: Column(
                children: [
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        Align(
                          alignment: Alignment.centerRight,
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: colors.surfaceVariant,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Text(
                              'Rediseña la hoja de agentes y que Claude lo '
                              'pruebe.',
                              style: TextStyle(color: colors.textPrimary),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Vale. Se lo encargo a Claude Code.',
                          style: TextStyle(color: colors.textPrimary),
                        ),
                        const SizedBox(height: 8),
                        _delegated(env.connection, env, [
                          for (final w in works) w['id'] as String,
                        ]),
                      ],
                    ),
                  ),
                  WorkChatBand(
                    connection: env.connection,
                    hub: env.hub,
                    sessions: const {chatSession},
                    session: chatSession,
                    profile: 'atlas',
                    finishedTurns: turns,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: Container(
                      height: 52,
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      decoration: ShapeDecoration(
                        color: colors.surface,
                        shape: StadiumBorder(
                          side: BorderSide(color: colors.divider),
                        ),
                      ),
                      child: Text(
                        'Escribe a xPeta…',
                        style: TextStyle(color: colors.textSecondary),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
  await settle(tester);
  return env;
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugWorkNow = () => DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000);
  });
  tearDown(() {
    debugWorkNow = DateTime.now;
    WorkFeed.disposeShared();
  });

  for (final MapEntry(key: tag, value: size) in _sizes.entries) {
    testWidgets('T: chat, pill with agents at work ($tag)', (tester) async {
      _view(tester, size);
      await _chat(tester, tFour());
      await _shot(tester, 'T-01-chat-pildora-$tag');
      await endWork(tester);
    });

    testWidgets('T: «Agentes» from the pill ($tag)', (tester) async {
      _view(tester, size);
      await _chat(tester, tFour());
      await tester.tap(find.byKey(const ValueKey('work-agents-pill')));
      await settle(tester);
      await _shot(tester, 'T-02-hoja-agentes-$tag');
      await endWork(tester);
    });

    testWidgets('T: «Agentes», «Terminados» unfolded ($tag)', (tester) async {
      _view(tester, size);
      await _chat(tester, tFour());
      await tester.tap(find.byKey(const ValueKey('work-agents-pill')));
      await settle(tester);
      final ended = find.byKey(const ValueKey('work-agents-ended'));
      if (ended.evaluate().isNotEmpty) {
        await tester.tap(ended);
        await settle(tester);
      }
      await _shot(tester, 'T-02b-hoja-terminados-$tag');
      await endWork(tester);
    });

    testWidgets('T: «Agentes», a helper unfolded ($tag)', (tester) async {
      _view(tester, size);
      final env = await _chat(tester, [workingRow()]);
      env.client.answers['session.resume'] = tResumeWithSteps;
      await tester.tap(find.byKey(const ValueKey('work-agents-pill')));
      await settle(tester);
      final helper = find.byKey(const ValueKey('work-agents-row-$tHelper'));
      if (helper.evaluate().isNotEmpty) {
        await tester.tap(helper);
        await settle(tester);
      }
      await _shot(tester, 'T-06-hoja-subagente-$tag');
      await endWork(tester);
    });

    testWidgets('T: chat, nothing at work ($tag)', (tester) async {
      _view(tester, size);
      await _chat(tester, tEnded());
      await _shot(tester, 'T-03-chat-sin-activos-$tag');
      await endWork(tester);
    });

    testWidgets('T: permission pill ($tag)', (tester) async {
      _view(tester, size);
      await _chat(tester, tFour(), needs: [tFileNeed()]);
      await _shot(tester, 'T-04-permiso-$tag');
      await endWork(tester);
    });

    testWidgets('T: an agent\'s chat header ($tag)', (tester) async {
      _view(tester, size);
      final env = FakeWork();
      serve(env, tFour());
      await tester.pumpWidget(const SizedBox());
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      await settle(tester);
      await tester.pumpWidget(
        _frame(
          WorkAgentChat(
            connection: env.connection,
            workId: tWorking,
            session: tWorkingSession,
            hub: env.hub,
          ),
        ),
      );
      await settle(tester);
      await _shot(tester, 'T-05-chat-agente-$tag');
      await endWork(tester);
    });
  }
}
