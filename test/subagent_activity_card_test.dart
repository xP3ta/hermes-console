import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/widgets/hermes_stop_circle.dart';
import 'package:hermes_android/core/design/list.dart' show HermesListRow;
import 'package:hermes_android/core/design/tokens.dart' show HermesType;
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/models/session_activity.dart';
import 'package:hermes_android/core/models/subagent_activity.dart';
import 'package:hermes_android/core/screens/subagent_detail_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart'
    show ProfileTranscriptAccessRequired;
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_live_work.dart';
import 'package:hermes_android/core/widgets/subagent_activity_card.dart';
import 'package:hermes_android/core/widgets/subagent_work_pill.dart';
import 'package:hermes_android/core/widgets/running_work.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'support/inter_font.dart';
import 'package:hermes_android/core/design/hicons.dart';

final SubagentActivityScope _scope = SubagentActivityScope(
  connectionId: 'connection-card',
  parentSessionId: 'parent-card',
  runtimeSessionId: 'runtime-card',
  turnEpoch: 1,
);

SubagentActivity _nativeActivity({
  String subagentId = 'child-card',
  String? childSessionId = 'child-session-card',
  String goalPreview = 'Revisar el proyecto',
  String? summaryPreview,
  SubagentActivityPhase phase = SubagentActivityPhase.running,
  String? model,
  String? activeToolName,
  int? toolCount,
  int? apiCalls,
  int? filesReadCount,
  int? filesWrittenCount,
  double? durationSeconds,
  SubagentTaskProgress? progress,
  String? detailPreview,
  String? activeToolPreview,
  DateTime? startedAt,
}) => SubagentActivity(
  key: SubagentActivityKey(
    scope: _scope,
    identityKind: SubagentIdentityKind.subagent,
    stableId: subagentId,
  ),
  source: SubagentActivitySource.native,
  phase: phase,
  subagentId: subagentId,
  childSessionId: childSessionId,
  details: SubagentActivityDetails(
    goalPreview: goalPreview,
    summaryPreview: summaryPreview,
    detailPreview: detailPreview,
    activeToolPreview: activeToolPreview,
    model: model,
    activeToolName: activeToolName,
    toolCount: toolCount,
    filesReadCount: filesReadCount,
    filesWrittenCount: filesWrittenCount,
    durationSeconds: durationSeconds,
    progress: progress,
    startedAt: startedAt,
    usage: apiCalls == null ? null : SubagentUsage(apiCalls: apiCalls),
  ),
);

SubagentActivity _legacyActivity() => SubagentActivity(
  key: SubagentActivityKey(
    scope: _scope,
    identityKind: SubagentIdentityKind.legacyToolCall,
    stableId: 'legacy-call-card',
  ),
  source: SubagentActivitySource.legacyDelegateTask,
  phase: SubagentActivityPhase.running,
  legacyToolCallId: 'legacy-call-card',
  details: const SubagentActivityDetails(),
);

Widget _host(Widget child, {Locale locale = const Locale('es')}) => MaterialApp(
  locale: locale,
  theme: AppTheme.fromId('dark'),
  localizationsDelegates: const [
    Strings.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: Strings.supportedLocales,
  home: Scaffold(body: SafeArea(child: child)),
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  setUpAll(loadInterFont);

  group('in-chat row', () {
    testWidgets(
      'ordinary thinking writing and tool phases never create a supplemental pill',
      (tester) async {
        for (final snapshot in [
          const ActivitySnapshot(turnActive: true, headline: 'Pensando'),
          const ActivitySnapshot(turnActive: true, headline: 'Respondiendo'),
          const ActivitySnapshot(
            turnActive: true,
            current: ActivityStep(
              id: 'web',
              kind: ActivityStepKind.tool,
              label: 'web_extract',
              status: ActivityStepStatus.running,
            ),
          ),
        ]) {
          await tester.pumpWidget(
            _host(
              SubagentActivityCard(
                activities: const [],
                turnWorking: true,
                turnSnapshot: snapshot,
              ),
            ),
          );
          expect(
            find.byKey(const ValueKey('subagent-work-pill')),
            findsNothing,
          );
        }
      },
    );

    testWidgets(
      'supplemental states are centered and only agents carry a clock',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final now = DateTime.utc(2026, 11, 4, 12, 1);
        final cases =
            <
              ({
                List<SubagentActivity> agents,
                ActivitySnapshot snapshot,
                int queued,
                String text,
              })
            >[
              (
                agents: [
                  _nativeActivity(
                    startedAt: now.subtract(const Duration(seconds: 20)),
                  ),
                ],
                snapshot: ActivitySnapshot.idle,
                queued: 0,
                text: 'Esperando a 1 subagente 0:20',
              ),
              (
                agents: [],
                snapshot: ActivitySnapshot.idle,
                queued: 1,
                text: '1 en cola',
              ),
              (
                agents: [],
                snapshot: const ActivitySnapshot(waitingForUser: true),
                queued: 0,
                text: 'Esperando tu respuesta',
              ),
              (
                agents: [],
                snapshot: const ActivitySnapshot(
                  goal: SessionActivityGoal(title: 'Goal', status: 'active'),
                ),
                queued: 0,
                text: '1 proceso',
              ),
              (
                agents: [],
                snapshot: const ActivitySnapshot(
                  goal: SessionActivityGoal(title: 'Goal', status: 'active'),
                ),
                queued: 1,
                text: '1 proceso',
              ),
            ];
        for (final scale in [1.0, 2.0]) {
          for (final value in cases) {
            await tester.pumpWidget(
              _host(
                MediaQuery(
                  data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                  child: SubagentActivityCard(
                    activities: value.agents,
                    turnWorking: true,
                    turnSnapshot: value.snapshot,
                    queuedCount: value.queued,
                    clock: () => now,
                  ),
                ),
              ),
            );
            final pill = find.byKey(const ValueKey('activity-pill'));
            expect(pill, findsOneWidget);
            expect(tester.getCenter(pill).dx, closeTo(160, .5));
            expect(
              find.byKey(const ValueKey('subagent-work-chevron')),
              findsOneWidget,
            );
            expect(
              tester
                  .widget<Text>(
                    find.byKey(const ValueKey('subagent-work-clock')),
                  )
                  .data,
              value.text,
            );
            if (value.text == '1 proceso') {
              expect(find.text('1 proceso'), findsOneWidget);
            }
            expect(find.text('0/0'), findsNothing);
            expect(tester.takeException(), isNull);
          }
        }
      },
    );

    testWidgets('a pending question wins over an unconfirmed agent roster', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          SubagentActivityCard(
            activities: [_nativeActivity(phase: SubagentActivityPhase.unknown)],
            unconfirmed: true,
            turnWorking: true,
            turnSnapshot: const ActivitySnapshot(
              turnActive: true,
              waitingForUser: true,
            ),
          ),
        ),
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('subagent-work-clock')))
            .data,
        'Esperando tu respuesta',
      );
    });

    testWidgets('background counter includes the schedule and goal rows', (
      tester,
    ) async {
      const schedule = SessionActivitySchedule(
        kind: SessionActivityScheduleKind.loop,
        status: 'active',
        interval: Duration(minutes: 5),
        lastRunAt: null,
        nextDueAt: null,
        runCount: 0,
      );
      for (final snapshot in [
        const ActivitySnapshot(schedules: [schedule]),
        const ActivitySnapshot(
          goal: SessionActivityGoal(title: 'Goal only', status: 'active'),
        ),
        const ActivitySnapshot(
          schedules: [schedule],
          goal: SessionActivityGoal(title: 'Both', status: 'active'),
        ),
      ]) {
        final notifier = ValueNotifier(snapshot);
        await tester.pumpWidget(
          _host(
            SubagentActivityCard(
              activities: const [],
              turnWorking: true,
              turnSnapshot: snapshot,
              backgroundSectionBuilder: (context, close) =>
                  RunningWork(snapshot: notifier, showSubagents: false),
            ),
          ),
        );
        expect(
          tester
              .widget<SubagentWorkPill>(find.byType(SubagentWorkPill))
              .processCount,
          snapshot.backgroundCount,
        );
        await tester.tap(find.byKey(const ValueKey('subagent-work-chevron')));
        await _settle(tester);
        expect(
          find.byKey(const ValueKey('running-loop-0')),
          snapshot.schedules.isEmpty ? findsNothing : findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('running-goal')),
          snapshot.goal == null ? findsNothing : findsOneWidget,
        );
        Navigator.of(
          tester.element(find.byKey(const ValueKey('subagent-panel'))),
        ).pop();
        await _settle(tester);
        await tester.pumpWidget(const SizedBox());
        notifier.dispose();
      }
    });

    testWidgets('a retained closed live agent has a real row for its count', (
      tester,
    ) async {
      final child = _nativeActivity();
      await tester.pumpWidget(
        _host(
          SubagentActivityCard(
            activities: const [],
            reopenable: [child],
            safeChildCount: 1,
            queuedCount: 1,
            turnWorking: true,
          ),
        ),
      );
      expect(find.text('0/1'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('subagent-work-chevron')));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('subagent-row-child-card')),
        findsOneWidget,
      );
      expect(find.text('1 agente · Sin confirmar'), findsNothing);
    });

    testWidgets('a partial roster lists the unknown remainder of its count', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          SubagentActivityCard(
            activities: [_nativeActivity()],
            safeChildCount: 2,
            turnWorking: true,
          ),
        ),
      );
      expect(find.text('0/2'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('subagent-work-chevron')));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('subagent-row-child-card')),
        findsOneWidget,
      );
      expect(find.text('1 agente · Sin confirmar'), findsOneWidget);
    });

    testWidgets(
      'activity sheet caches unchanged inputs and locks existing controls',
      (tester) async {
        final controller = SubagentActivityController();
        addTearDown(controller.counts.dispose);
        final child = _nativeActivity();
        late StateSetter rebuild;
        var signature = 0;
        var locked = false;
        var builds = 0;
        var actions = 0;
        var headline = '';
        await tester.pumpWidget(
          _host(
            StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return SubagentActivityCard(
                  activities: [child],
                  controller: controller,
                  turnWorking: true,
                  turnSnapshot: ActivitySnapshot(headline: headline),
                  queuedCount: 1,
                  sectionSignature: signature,
                  interactionsLocked: locked,
                  queueSectionBuilder: (context) {
                    builds++;
                    return TextButton(
                      onPressed: () => actions++,
                      child: Text('Queue action $signature'),
                    );
                  },
                );
              },
            ),
          ),
        );
        controller.open();
        await _settle(tester);
        final before = builds;
        for (var i = 0; i < 30; i++) {
          rebuild(() => headline = '$i');
          await tester.pump();
        }
        expect(
          builds,
          before,
          reason: 'turn-only bumps do not republish the sheet roster',
        );
        rebuild(() => signature++);
        await tester.pump();
        await tester.pump();
        expect(builds, before + 1);
        expect(find.text('Queue action 1'), findsOneWidget);
        rebuild(() => locked = true);
        await tester.pump();
        await tester.pump();
        await tester.tap(find.text('Queue action 1'), warnIfMissed: false);
        expect(actions, 0);
        final ignore = find.ancestor(
          of: find.text('Queue action 1'),
          matching: find.byType(IgnorePointer),
        );
        expect(
          ignore.evaluate().any((e) => (e.widget as IgnorePointer).ignoring),
          isTrue,
        );
        Navigator.of(
          tester.element(find.byKey(const ValueKey('subagent-panel'))),
        ).pop();
        await _settle(tester);
        controller.open();
        await _settle(tester);
        expect(find.byKey(const ValueKey('subagent-panel')), findsNothing);
      },
    );

    testWidgets(
      'status describes pending agents and questions, never the normal tool phase',
      (tester) async {
        final agents = [
          for (final id in ['a', 'b', 'c']) _nativeActivity(subagentId: id),
        ];
        Future<String?> show(ActivitySnapshot snapshot) async {
          await tester.pumpWidget(
            _host(
              SubagentActivityCard(
                activities: agents,
                turnWorking: true,
                turnSnapshot: snapshot,
              ),
            ),
          );
          return tester
              .widget<Text>(find.byKey(const ValueKey('subagent-work-clock')))
              .data;
        }

        expect(
          await show(const ActivitySnapshot(turnActive: true)),
          contains('Esperando a 3 subagentes'),
        );
        const tool = ActivityStep(
          id: 'cmd',
          kind: ActivityStepKind.tool,
          label: 'terminal',
          detail: 'npm test',
          status: ActivityStepStatus.running,
        );
        expect(
          await show(const ActivitySnapshot(turnActive: true, current: tool)),
          contains('Esperando a 3 subagentes'),
        );
        expect(
          await show(
            const ActivitySnapshot(
              turnActive: true,
              current: tool,
              waitingForUser: true,
            ),
          ),
          contains('Esperando tu respuesta'),
        );
        expect(find.text('0/3'), findsOneWidget);
      },
    );

    testWidgets('agents keep a single compact status/count line during tools', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final now = DateTime.utc(2026, 11, 3, 12, 4, 19);
      await tester.pumpWidget(
        _host(
          SubagentActivityCard(
            activities: [_nativeActivity()],
            turnWorking: true,
            turnStartedAt: now.subtract(
              const Duration(minutes: 4, seconds: 19),
            ),
            clock: () => now,
            turnSnapshot: const ActivitySnapshot(
              turnActive: true,
              current: ActivityStep(
                id: 'tool',
                kind: ActivityStepKind.tool,
                label: 'read_file',
                detail: 'very-long-source-file.dart',
                status: ActivityStepStatus.running,
              ),
            ),
          ),
        ),
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('subagent-work-clock')))
            .data,
        contains('4:19'),
      );
      expect(find.text('0/1'), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('subagent-work-clock')))
            .data,
        isNot(contains('very-long-source-file.dart')),
      );
      expect(find.byIcon(HIcons.keyboard_arrow_down_rounded), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const ValueKey('subagent-work-pill'))).height,
        lessThanOrEqualTo(40),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'unconfirmed count-only roster never claims that children are working',
      (tester) async {
        final controller = SubagentActivityController();
        await tester.pumpWidget(
          _host(
            SubagentActivityCard(
              activities: const [],
              background: true,
              safeChildCount: 2,
              unconfirmed: true,
              controller: controller,
            ),
          ),
        );
        await _settle(tester);
        expect(find.text('Sin confirmar'), findsWidgets);
        expect(controller.counts.value, const SubagentGroupCount(0, 2));
        expect(find.textContaining('Trabajando'), findsNothing);
      },
    );

    testWidgets('pill opens the agents sheet, including a single child', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          SubagentActivityCard(
            activities: [
              _nativeActivity(durationSeconds: 83, model: 'Codex · 6.1 Sol'),
            ],
            canSteer: (_) => true,
            canInterrupt: (_) => false,
          ),
        ),
      );
      expect(find.text('0/1'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('subagent-work-chevron')));
      await _settle(tester);
      expect(find.text('Agentes'), findsOneWidget);
      expect(find.text('Revisar el proyecto'), findsOneWidget);
      expect(find.text('Codex · 6.1 Sol'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Trabajando, 1:23')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('subagent-stop-child-card')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('subagent-row-child-card')));
      await _settle(tester);
      expect(find.byType(SubagentDetailScreen), findsOneWidget);
    });

    testWidgets('sheet stops only capable live agents and preserves unknown', (
      tester,
    ) async {
      final stopped = <String>[];
      final gate = Completer<bool>();
      await tester.pumpWidget(
        _host(
          SubagentActivityCard(
            activities: [
              _nativeActivity(subagentId: 'a'),
              _nativeActivity(subagentId: 'b'),
              _nativeActivity(
                subagentId: 'done',
                phase: SubagentActivityPhase.completed,
              ),
              _nativeActivity(
                subagentId: 'unknown',
                phase: SubagentActivityPhase.unknown,
              ),
            ],
            canSteer: (_) => true,
            canInterrupt: (a) => a.subagentId != 'b',
            onStopRequested: (a) {
              stopped.add(a.subagentId!);
              return gate.future;
            },
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('subagent-work-chevron')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('subagent-stop-a')), findsOneWidget);
      for (final id in ['b', 'done', 'unknown']) {
        expect(find.byKey(ValueKey('subagent-stop-$id')), findsNothing);
      }
      expect(find.text('Sin confirmar'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('subagent-stop-a')));
      await tester.pump();
      expect(stopped, ['a']);
      // Hoja v58: the sheet's one stop (HermesStopCircle), disabled while
      // the stop is under way.
      expect(
        tester
            .widget<HermesStopCircle>(
              find.byKey(const ValueKey('subagent-stop-a')),
            )
            .onPressed,
        isNull,
      );
      gate.complete(true);
      await tester.pump();
    });

    testWidgets('terminal roster wins over a stale generic background hint', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          SubagentActivityCard(
            activities: [_nativeActivity(phase: SubagentActivityPhase.running)],
            background: true,
            unconfirmed: true,
          ),
        ),
      );
      await tester.pumpWidget(
        _host(
          SubagentActivityCard(
            activities: [
              _nativeActivity(phase: SubagentActivityPhase.completed),
            ],
            background: true,
            unconfirmed: true,
          ),
        ),
      );
      expect(find.byKey(const ValueKey('subagent-work-pill')), findsNothing);
      expect(find.text('1 agente'), findsNothing);
      expect(find.textContaining('Trabajando'), findsNothing);
      expect(find.text('Sin confirmar'), findsNothing);
    });

    testWidgets('the unified pill still opens the floating list', (
      tester,
    ) async {
      final controller = SubagentActivityController();
      await tester.pumpWidget(
        _host(
          SubagentActivityCard(
            controller: controller,
            activities: [
              _nativeActivity(subagentId: 'a', goalPreview: 'Auditar Android'),
              _nativeActivity(subagentId: 'b', goalPreview: 'Revisar iOS'),
            ],
            canSteer: (_) => true,
            canInterrupt: (_) => false,
          ),
        ),
      );
      controller.open();
      await _settle(tester);
      expect(find.byKey(const ValueKey('subagent-panel')), findsOneWidget);
      expect(find.byKey(const ValueKey('subagent-row-a')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('subagent-row-b')));
      await _settle(tester);
      expect(find.byType(SubagentDetailScreen), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('non-owner surface never reveals goals or ids', (tester) async {
      const privateGoal = 'PRIVATE_SUBAGENT_GOAL';
      const privateResult = 'PRIVATE_SUBAGENT_RESULT';
      const privateId = 'PRIVATE_SUBAGENT_ID';
      await tester.pumpWidget(
        _host(
          SubagentActivityCard(
            activities: [
              _nativeActivity(
                subagentId: privateId,
                goalPreview: privateGoal,
                summaryPreview: privateResult,
                detailPreview: 'PRIVATE_REASONING',
                activeToolPreview: 'PRIVATE_TOOL_INPUT',
              ),
            ],
            canInterrupt: (_) => false,
          ),
        ),
      );
      for (final t in [privateGoal, privateResult, privateId]) {
        expect(find.textContaining(t), findsNothing);
      }
      await tester.tap(find.byKey(const ValueKey('subagent-work-chevron')));
      await _settle(tester);
      // Unfolded, the row describes the task with its masked goal (the
      // approved video); it still shows no result and no id.
      expect(find.textContaining(privateGoal), findsOneWidget);
      expect(
        find.byKey(const ValueKey('subagent-row-description-$privateId')),
        findsOneWidget,
      );
      for (final t in [privateResult, privateId]) {
        expect(find.textContaining(t), findsNothing);
      }
      await tester.tap(find.byKey(ValueKey('subagent-row-$privateId')));
      await _settle(tester);
      expect(find.byType(SubagentDetailScreen), findsOneWidget);
      for (final t in [
        privateGoal,
        privateResult,
        privateId,
        'PRIVATE_REASONING',
        'PRIVATE_TOOL_INPUT',
      ]) {
        expect(find.textContaining(t), findsNothing, reason: t);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('2x text at 320 keeps sheet rows bounded', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: SubagentActivityCard(
                activities: [
                  _nativeActivity(goalPreview: 'objetivo largo ' * 30),
                ],
                canSteer: (_) => true,
                canInterrupt: (_) => true,
                onStopRequested: (_) async => true,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('subagent-work-chevron')));
      await _settle(tester);
      expect(tester.takeException(), isNull);
    });
  });

  group('historical completion row', () {
    testWidgets('homogeneous completion is terminal and privacy-safe', (
      tester,
    ) async {
      const privateId = 'sa-private-should-not-render';
      await tester.pumpWidget(
        _host(
          SubagentCompletionCard(
            data: SubagentCompletionCardData(
              completionKey: 'completion-safe',
              delegationId: 'deleg_c0ffee12',
              taskCount: 1,
              completedCount: 1,
              failedCount: 0,
              durationSeconds: 0.05,
              subagentIds: const [privateId],
            ),
          ),
        ),
      );
      expect(find.bySemanticsLabel(RegExp('1 completado')), findsWidgets);
      expect(find.textContaining(privateId), findsNothing);
      expect(find.textContaining('deleg_c0ffee12'), findsNothing);
      expect(find.text('Detener'), findsNothing);
    });

    testWidgets('failures are the headline and ids stay hidden', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          SubagentCompletionCard(
            data: SubagentCompletionCardData(
              completionKey: 'mixed',
              delegationId: 'deleg_mixed',
              taskCount: 3,
              completedCount: 2,
              failedCount: 1,
              subagentIds: const ['sa-one', 'sa-two', 'sa-three'],
            ),
          ),
        ),
      );
      expect(find.text('Subagentes · 3/3'), findsOneWidget);
      expect(find.text('1 falló · 2 completados'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('1 falló')), findsWidgets);
      expect(find.textContaining('sa-one'), findsNothing);
      expect(find.textContaining('deleg_mixed'), findsNothing);
    });
  });

  group('detail page', () {
    Future<ValueNotifier<List<SubagentActivity>>> pumpDetail(
      WidgetTester tester,
      SubagentActivity activity, {
      bool canInterrupt = true,
      bool canSteer = true,
      SubagentStopRequester? onStop,
      SubagentSteerSender? onSteer,
      SubagentTailLoader? onTail,
      SubagentTailScheduler? scheduler,
      ValueChanged<SubagentActivity>? onOpen,
      RouteObserver<PageRoute<dynamic>>? observer,
      bool hideGoal = false,
      TextScaler textScaler = TextScaler.noScaling,
    }) async {
      final roster = ValueNotifier<List<SubagentActivity>>([activity]);
      addTearDown(roster.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          theme: AppTheme.fromId('dark'),
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          navigatorObservers: [?observer],
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: textScaler),
            child: child!,
          ),
          home: SubagentDetailScreen(
            roster: roster,
            activityKey: activity.key,
            parentTitle: 'Chat de prueba',
            canInterrupt: (_) => canInterrupt,
            onStopRequested: onStop,
            canSteer: (_) => canSteer,
            onSteer: onSteer,
            onTail: onTail,
            onOpenConversation: onOpen,
            scheduleTailPoll: scheduler,
            clock: () => DateTime.utc(2026, 9, 27, 12),
            routeObserver: observer ?? RouteObserver<PageRoute<dynamic>>(),
            hideGoal: hideGoal,
          ),
        ),
      );
      await tester.pump();
      return roster;
    }

    testWidgets('running: goal title, status, Stop primary, no dead buttons', (
      tester,
    ) async {
      SubagentActivity? stopped;
      await pumpDetail(
        tester,
        _nativeActivity(durationSeconds: 83, toolCount: 4),
        onStop: (a) async {
          stopped = a;
          return true;
        },
      );
      expect(find.text('Revisar el proyecto'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Trabajando, 1:23')), findsWidgets);
      expect(
        find.byKey(const ValueKey('subagent-detail-stop')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('subagent-detail-open')), findsNothing);
      for (final dead in ['Duplicar', 'Archivar', 'Eliminar', 'Reanudar']) {
        expect(find.text(dead), findsNothing);
      }
      expect(find.text('4 herramientas usadas'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('subagent-detail-stop')));
      await tester.pump();
      expect(stopped, isNotNull);
      // the owner, style 1: a glass pill, not a filled button.
      final button = tester.widget<TextButton>(
        find.descendant(
          of: find.byKey(const ValueKey('subagent-detail-stop')),
          matching: find.byType(TextButton),
        ),
      );
      expect(button.onPressed, isNull, reason: 'stays pending until terminal');
    });

    testWidgets('finished: result block and Open conversation primary', (
      tester,
    ) async {
      SubagentActivity? opened;
      await pumpDetail(
        tester,
        _nativeActivity(
          phase: SubagentActivityPhase.completed,
          summaryPreview: 'Todo revisado, 3 fallos corregidos.',
        ),
        onOpen: (a) => opened = a,
      );
      expect(find.byKey(const ValueKey('subagent-detail-stop')), findsNothing);
      expect(find.text('Todo revisado, 3 fallos corregidos.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('subagent-detail-open')));
      expect(opened, isNotNull);
      expect(find.byKey(const ValueKey('subagent-steer-input')), findsNothing);
    });

    testWidgets('private fields never render; metrics stay collapsed', (
      tester,
    ) async {
      await pumpDetail(
        tester,
        _nativeActivity(
          model: 'model-x',
          apiCalls: 5,
          detailPreview: 'PRIVATE_REASONING',
          activeToolPreview: 'PRIVATE_TOOL_INPUT',
          summaryPreview: 'PRIVATE_RESULT_WHILE_RUNNING',
          subagentId: 'PRIVATE_OPAQUE_ID',
        ),
      );
      for (final t in [
        'PRIVATE_REASONING',
        'PRIVATE_TOOL_INPUT',
        'PRIVATE_OPAQUE_ID',
      ]) {
        expect(find.textContaining(t), findsNothing, reason: t);
      }
      // What it has written so far is the (partial) result; its thinking
      // waits in a closed fold.
      expect(find.text('RESULTADO PARCIAL'), findsOneWidget);
      expect(
        find.textContaining('PRIVATE_RESULT_WHILE_RUNNING', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('model-x'), findsNothing);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('subagent-detail-technical')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      // Open the fold through the row's own callback: where the row sits in
      // the (now longer) page is not what this test is about.
      tester
          .widget<HermesListRow>(
            find.byKey(const ValueKey('subagent-detail-technical')),
          )
          .onTap!();
      await tester.pump();
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -400));
      await tester.pump();
      expect(find.text('model-x', skipOffstage: false), findsOneWidget);
      expect(
        find.text('Llamadas a la API', skipOffstage: false),
        findsOneWidget,
      );
    });

    testWidgets('hideGoal keeps the goal private', (tester) async {
      await pumpDetail(tester, _nativeActivity(), hideGoal: true);
      expect(find.text('Revisar el proyecto'), findsNothing);
      expect(find.text('Subagente'), findsWidgets);
    });

    testWidgets('legacy child: no stop, no open, no steer', (tester) async {
      await pumpDetail(
        tester,
        _legacyActivity(),
        canInterrupt: false,
        canSteer: false,
        onOpen: (_) {},
      );
      expect(find.byKey(const ValueKey('subagent-detail-stop')), findsNothing);
      expect(find.byKey(const ValueKey('subagent-detail-open')), findsNothing);
      expect(
        find.byKey(const ValueKey('subagent-detail-open-row')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('subagent-steer-input')), findsNothing);
    });

    testWidgets('steer: queued clears and explains; rejection keeps draft', (
      tester,
    ) async {
      var status = 'rejected';
      await pumpDetail(
        tester,
        _nativeActivity(),
        onSteer: (_, _) async => SubagentSteerView(status: status),
      );
      final input = find.byKey(const ValueKey('subagent-steer-input'));
      final send = find.byKey(const ValueKey('subagent-steer-send'));
      await tester.enterText(input, 'Conserva este borrador');
      await tester.pump();
      await tester.tap(send);
      await tester.pump();
      expect(find.text('Conserva este borrador'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('No aceptó la indicación')),
        findsOneWidget,
      );
      status = 'queued';
      await tester.tap(send);
      await tester.pump();
      expect(find.text('Conserva este borrador'), findsNothing);
      expect(
        find.bySemanticsLabel(
          RegExp('Enviado · lo aplicará en su próximo paso'),
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp('puede que no llegue a leerlo')),
        findsOneWidget,
      );
      expect(tester.getSize(send).height, greaterThanOrEqualTo(48));
    });

    testWidgets('live tail: appends, adapts interval, stops when covered', (
      tester,
    ) async {
      final observer = RouteObserver<PageRoute<dynamic>>();
      final scheduled = <(Duration, VoidCallback)>[];
      var calls = 0;
      var content = 'línea 1';
      await pumpDetail(
        tester,
        _nativeActivity(),
        observer: observer,
        scheduler: (delay, cb) {
          final entry = (delay, cb);
          scheduled.add(entry);
          return () => scheduled.remove(entry);
        },
        onTail: (_) async {
          calls++;
          return SubagentTailView(
            available: true,
            content: content,
            truncated: false,
          );
        },
      );
      await tester.pump();
      expect(calls, 1);
      expect(find.text('línea 1'), findsOneWidget);
      expect(scheduled.single.$1, SubagentDetailScreen.tailFast);

      // Unchanged → interval grows towards the slow cap.
      var next = scheduled.removeLast();
      next.$2();
      await tester.pump();
      expect(calls, 2);
      expect(scheduled.single.$1, greaterThan(SubagentDetailScreen.tailFast));

      // New output → appended, back to fast.
      content = 'línea 1\nlínea 2';
      next = scheduled.removeLast();
      next.$2();
      await tester.pump();
      expect(find.text('línea 1\nlínea 2'), findsOneWidget);
      expect(scheduled.single.$1, SubagentDetailScreen.tailFast);

      // Covered by another route → no pending poll.
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      nav.push(MaterialPageRoute<void>(builder: (_) => const SizedBox()));
      await _settle(tester);
      expect(scheduled, isEmpty);
      final covered = calls;

      // Uncovered → resumes immediately.
      nav.pop();
      await _settle(tester);
      expect(calls, covered + 1);

      // App paused → stops; resumed → polls again.
      scheduled.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(scheduled, isEmpty);
      final paused = calls;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(calls, paused + 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('live tail follows child events instead of waiting a poll', (
      tester,
    ) async {
      final scheduled = <(Duration, VoidCallback)>[];
      var calls = 0;
      var content = 'línea 1';
      Completer<SubagentTailView>? gate;
      final roster = await pumpDetail(
        tester,
        _nativeActivity(),
        scheduler: (delay, cb) {
          final entry = (delay, cb);
          scheduled.add(entry);
          return () => scheduled.remove(entry);
        },
        onTail: (_) {
          calls++;
          final pending = gate;
          if (pending != null) return pending.future;
          return Future.value(
            SubagentTailView(
              available: true,
              content: content,
              truncated: false,
            ),
          );
        },
      );
      await tester.pump();
      expect(calls, 1);
      // Back off to the slow cadence while nothing changes.
      for (var i = 0; i < 4; i++) {
        scheduled.removeLast().$2();
        await tester.pump();
      }
      expect(calls, 5);
      expect(scheduled.single.$1, SubagentDetailScreen.tailSlow);

      // A child event lands: the tail is read on that frame, not 5 s later.
      content = 'línea 1\nlínea 2';
      roster.value = [_nativeActivity(activeToolName: 'terminal')];
      await tester.pump();
      expect(calls, 6);
      expect(find.text('línea 1\nlínea 2'), findsOneWidget);
      expect(scheduled.single.$1, SubagentDetailScreen.tailFast);

      // A burst while a read is in flight coalesces into one follow-up read.
      gate = Completer<SubagentTailView>();
      roster.value = [_nativeActivity(activeToolName: 'read_file')];
      await tester.pump();
      expect(calls, 7);
      roster.value = [_nativeActivity(activeToolName: 'search_files')];
      await tester.pump();
      roster.value = [_nativeActivity(activeToolName: 'write_file')];
      await tester.pump();
      expect(calls, 7);
      final inFlight = gate;
      gate = null;
      content = 'línea 1\nlínea 2\nlínea 3';
      inFlight.complete(
        const SubagentTailView(
          available: true,
          content: 'línea 1\nlínea 2',
          truncated: false,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(calls, 8);
      expect(find.text('línea 1\nlínea 2\nlínea 3'), findsOneWidget);
      expect(scheduled, hasLength(1));

      // A roster notification without a change to this child reads nothing.
      roster.value = List.of(roster.value);
      await tester.pump();
      expect(calls, 8);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('terminal child never polls the tail', (tester) async {
      var calls = 0;
      await pumpDetail(
        tester,
        _nativeActivity(phase: SubagentActivityPhase.completed),
        onTail: (_) async {
          calls++;
          return const SubagentTailView(
            available: true,
            content: 'x',
            truncated: false,
          );
        },
      );
      await tester.pump();
      expect(calls, 0);
      expect(find.byKey(const ValueKey('subagent-live-panel')), findsNothing);
    });

    testWidgets('tail transport failure keeps the last valid output', (
      tester,
    ) async {
      final scheduled = <VoidCallback>[];
      var calls = 0;
      await pumpDetail(
        tester,
        _nativeActivity(),
        scheduler: (_, cb) {
          scheduled.add(cb);
          return () => scheduled.remove(cb);
        },
        onTail: (_) {
          calls++;
          if (calls == 1) {
            return Future.value(
              const SubagentTailView(
                available: true,
                content: 'Última salida válida',
                truncated: false,
              ),
            );
          }
          return Future.error(StateError('transport'));
        },
      );
      await tester.pump();
      expect(find.text('Última salida válida'), findsOneWidget);
      scheduled.removeLast()();
      await tester.pump();
      expect(calls, 2);
      expect(find.text('Última salida válida'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('2x text at 390x844: no overflow, 48 dp targets', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await pumpDetail(
        tester,
        _nativeActivity(goalPreview: 'verificación larga ' * 20),
        onStop: (_) async => true,
        onSteer: (_, _) async => const SubagentSteerView(status: 'queued'),
        textScaler: const TextScaler.linear(2),
      );
      expect(tester.takeException(), isNull);
      expect(
        tester
            .getSize(find.byKey(const ValueKey('subagent-detail-stop')))
            .height,
        greaterThanOrEqualTo(48),
      );
    });

    test('live tail model appends and caps memory', () {
      var tail = const SubagentLiveTail();
      tail = tail.apply(
        const SubagentTailView(
          available: true,
          content: 'a\nb',
          truncated: false,
        ),
      );
      expect(tail.lines, ['a', 'b']);
      final r = tail.revision;
      tail = tail.apply(
        const SubagentTailView(
          available: true,
          content: 'a\nb',
          truncated: false,
        ),
      );
      expect(tail.revision, r);
      tail = tail.apply(
        const SubagentTailView(
          available: true,
          content: 'a\nbc\nd',
          truncated: false,
        ),
      );
      expect(tail.lines, ['a', 'bc', 'd']);
      final big = List.generate(1000, (i) => 'l$i').join('\n');
      tail = tail.apply(
        SubagentTailView(available: true, content: big, truncated: false),
      );
      expect(tail.lines.length, SubagentLiveTail.maxLines);
      expect(tail.truncated, isTrue);
      expect(tail.lines.last, 'l999');
    });
  });

  testWidgets('English copy has no Spanish', (tester) async {
    final roster = ValueNotifier<List<SubagentActivity>>([_nativeActivity()]);
    addTearDown(roster.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: SubagentDetailScreen(
          roster: roster,
          activityKey: roster.value.single.key,
          parentTitle: '',
          canInterrupt: (_) => true,
          onStopRequested: (_) async => true,
          canSteer: (_) => true,
          onSteer: (_, _) async => const SubagentSteerView(status: 'queued'),
          routeObserver: RouteObserver<PageRoute<dynamic>>(),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Stop'), findsOneWidget);
    expect(find.text('GUIDE'), findsOneWidget);
    expect(find.text('Detener'), findsNothing);
    expect(find.text('GUIAR'), findsNothing);
  });

  testWidgets('transcript page names the missing Dashboard access of a '
      'named profile and retries on demand', (tester) async {
    var loads = 0;
    await tester.pumpWidget(
      _host(
        SubagentTranscriptPage(
          title: 'Child',
          load: () async {
            loads += 1;
            throw const ProfileTranscriptAccessRequired();
          },
        ),
      ),
    );
    await _settle(tester);

    expect(
      find.textContaining('El historial de este perfil no se puede cargar'),
      findsOneWidget,
    );
    expect(loads, 1);
    await tester.pump(const Duration(seconds: 30));
    expect(loads, 1, reason: 'no automatic retry');

    await tester.tap(find.text('Reintentar'));
    await _settle(tester);
    expect(loads, 2);
  });

  // A goal that only rests (paused, or ended) is no «1» (owner, Fold, APK
  // 14051: «1/16» with 0 active), but it keeps the one pill, quiet, and the
  // pill opens the sheet where its Reanudar or Limpiar is.
  Future<_RestingRig> pumpResting(
    WidgetTester tester, {
    required String status,
    int queued = 0,
    List<SubagentActivity> activities = const [],
    Set<String> closedIds = const {},
  }) async {
    final rig = _RestingRig(
      ActivitySnapshot(
        goal: SessionActivityGoal(title: 'vale te dejo', status: status),
      ),
    );
    addTearDown(rig.dispose);
    await tester.pumpWidget(
      _host(
        SubagentActivityCard(
          activities: activities,
          closedIds: closedIds,
          turnWorking: false,
          capsule: true,
          live: rig.live,
          queuedCount: queued,
          onOpenQueue: () => rig.queueOpened++,
          turnSnapshot: rig.snapshot.value,
          backgroundSectionBuilder: (context, close) => RunningWork(
            snapshot: rig.snapshot,
            showSubagents: false,
            actions: RunningWorkActions(
              resumeGoal: () => rig.resumed++,
              clearGoal: () => rig.cleared++,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return rig;
  }

  // Quiet: in the total, never active, no clock nor spin.
  void expectQuiet(WidgetTester tester, _RestingRig rig) {
    expect(rig.live.state.active, 0);
    expect(rig.live.state.total, 1);
    expect(rig.live.state.working, isFalse);
    final pill = find.byKey(const ValueKey('work-pill'));
    expect(pill.hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('work-agents-pill')), findsNothing);
    expect(find.byKey(const ValueKey('work-pill-status')), findsNothing);
    expect(
      find.descendant(
        of: pill,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsNothing,
    );
  }

  /// Taps where the goal is said ('work-pill-detail'): never the queue's.
  Future<void> openFromRest(WidgetTester tester, String words) async {
    final rest = find.byKey(const ValueKey('work-pill-detail'));
    expect(rest.hitTestable(), findsOneWidget);
    expect(
      find.descendant(of: rest, matching: find.text(words)),
      findsOneWidget,
    );
    await tester.tap(rest);
    await _settle(tester);
    expect(find.byKey(const ValueKey('subagent-panel')), findsOneWidget);
  }

  testWidgets('a goal paused alone keeps a quiet pill that opens its '
      '«Reanudar»', (tester) async {
    final rig = await pumpResting(tester, status: 'paused');
    expectQuiet(tester, rig);
    await openFromRest(tester, 'Objetivo · en espera');
    final resume = find.byKey(const ValueKey('running-goal-action'));
    expect(
      find.descendant(of: resume, matching: find.text('Reanudar')),
      findsOneWidget,
    );
    await tester.tap(resume);
    await tester.pump();
    expect(rig.resumed, 1);
    expect(rig.queueOpened, 0);
  });

  testWidgets('the one pill counts only what is active: a goal that ended '
      'is no «1» (owner, Fold, APK 14051: «1/16» with 0 active), yet its '
      'quiet pill opens its «Limpiar»', (tester) async {
    final rig = await pumpResting(tester, status: 'done');
    expectQuiet(tester, rig);
    await openFromRest(tester, '1 terminado');
    final clear = find.byKey(const ValueKey('running-goal-clear'));
    expect(
      find.descendant(of: clear, matching: find.text('Limpiar')),
      findsOneWidget,
    );
    await tester.tap(clear);
    await tester.pump();
    expect(rig.cleared, 1);
  });

  testWidgets('a goal paused with a queue: one pill says both, the queue '
      'opens the queue and the goal its «Reanudar»', (tester) async {
    final rig = await pumpResting(tester, status: 'paused', queued: 1);
    expectQuiet(tester, rig);
    // One pill, the queue inside it (never a chip of its own).
    expect(find.byKey(const ValueKey('chat-work-chip')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('work-pill')),
        matching: find.byKey(const ValueKey('work-pill-queue')),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('work-pill-queue-tap')));
    await tester.pump();
    expect(rig.queueOpened, 1);
    expect(find.byKey(const ValueKey('subagent-panel')), findsNothing);
    await openFromRest(tester, 'Objetivo · en espera');
    await tester.tap(find.byKey(const ValueKey('running-goal-action')));
    await tester.pump();
    expect(rig.resumed, 1);
    expect(rig.queueOpened, 1);
  });

  testWidgets('a goal that ended beside a group the person closed keeps '
      'its quiet pill, without the closed agents, and its «Limpiar»', (
    tester,
  ) async {
    final child = _nativeActivity(phase: SubagentActivityPhase.completed);
    final rig = await pumpResting(
      tester,
      status: 'done',
      activities: [child],
      closedIds: {child.key.stableId},
    );
    // Past any «done» hold of the capsule.
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expectQuiet(tester, rig);
    expect(find.byKey(const ValueKey('work-pill-agents')), findsNothing);
    await openFromRest(tester, '1 terminado');
    // The sheet opens on its agents; the goal is one tab away, counted.
    final tabs = find.byKey(const ValueKey('delegates-tabs'));
    expect(tabs, findsOneWidget);
    expect(find.byKey(const ValueKey('running-goal-clear')), findsNothing);
    await tester.tap(
      find.descendant(of: tabs, matching: find.textContaining('1 proceso')),
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('running-goal-clear')));
    await tester.pump();
    expect(rig.cleared, 1);
  });

  // Hoja A (the owner, v41): the one pill's sheet («Trabajando · N activos»)
  // shows the chat's part as the agents' cards, then ONE small label
  // «EN SEGUNDO PLANO» with «Parar todo» as a red pill beside it, instead
  // of the agent's name and the title «Procesos en segundo plano».
  testWidgets('hoja A: «EN SEGUNDO PLANO» after the agents, «Parar todo» a '
      'red pill beside it', (tester) async {
    final live = ChatLiveWork();
    addTearDown(live.dispose);
    final processes = ValueNotifier(
      ActivitySnapshot(
        processes: [
          SessionActivityProcess(
            id: 'p1',
            command: 'python3 supervise_work.py',
            notifyOnComplete: true,
            startedAt: DateTime(2026, 10, 12, 9),
          ),
        ],
      ),
    );
    addTearDown(processes.dispose);
    var stops = 0;
    final showSection = ValueNotifier(false);
    addTearDown(showSection.dispose);
    await tester.pumpWidget(
      _host(
        SingleChildScrollView(
          child: Column(
            children: [
              SubagentActivityCard(
                activities: [_nativeActivity(subagentId: 'a')],
                turnWorking: true,
                capsule: true,
                live: live,
                liveName: 'xPeta',
                onStop: () => stops++,
                turnSnapshot: processes.value,
                backgroundSectionBuilder: (context, close) => RunningWork(
                  snapshot: processes,
                  showSubagents: false,
                  title: false,
                  actions: RunningWorkActions(stopProcess: (_) {}),
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: showSection,
                builder: (context, show, _) {
                  final section = live.section;
                  if (!show || section == null) return const SizedBox();
                  return section(context, () {});
                },
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(live.section, isNotNull);
    showSection.value = true;
    await _settle(tester);

    final label = find.byKey(const ValueKey('activity-background-label'));
    expect(label, findsOneWidget);
    // One small label in capitals: no agent name nor a second title.
    // Hoja v58: with its count, «EN SEGUNDO PLANO · N».
    final words = find.descendant(
      of: label,
      matching: find.textContaining(RegExp(r'^EN SEGUNDO PLANO( · \d+)?$')),
    );
    expect(words, findsOneWidget);
    expect(find.text('xPeta'), findsNothing);
    expect(find.text('Procesos en segundo plano'), findsNothing);
    final colors = AppTheme.fromId('dark').hermes;
    final style = tester.widget<Text>(words).style;
    expect(style?.fontSize, HermesType.caption.fontSize);
    expect(style?.color, colors.textSecondary);
    // After the agents' cards, before the processes.
    expect(
      tester.getTopLeft(label).dy,
      greaterThan(
        tester.getTopLeft(find.byKey(const ValueKey('subagent-row-a'))).dy,
      ),
    );
    expect(
      tester.getTopLeft(label).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('running-process-p1'))).dy,
      ),
    );
    // «Parar todo»: a red pill at the end of the label's row.
    final stop = find.byKey(const ValueKey('delegates-stop'));
    expect(find.descendant(of: label, matching: stop), findsOneWidget);
    expect(
      find.descendant(of: stop, matching: find.text('Parar todo')),
      findsOneWidget,
    );
    final button = tester.widget<TextButton>(
      find.descendant(of: stop, matching: find.byType(TextButton)),
    );
    const none = <WidgetState>{};
    expect(button.style?.foregroundColor?.resolve(none), colors.error);
    final fill = button.style!.backgroundColor!.resolve(none)!;
    expect(fill.withValues(alpha: 1), colors.error);
    expect(fill.a, inExclusiveRange(0, 1));
    expect(button.style?.shape?.resolve(none), isA<StadiumBorder>());
    expect(
      tester.getTopRight(stop).dx,
      greaterThan(tester.getCenter(label).dx),
    );
    await tester.tap(stop);
    await tester.pump();
    expect(stops, 1);
    await tester.pumpWidget(const SizedBox());
  });
}

/// The pill's host for a goal that rests: what its sheet's buttons did.
class _RestingRig {
  _RestingRig(ActivitySnapshot snapshot) : snapshot = ValueNotifier(snapshot);

  final ChatLiveWork live = ChatLiveWork();
  final ValueNotifier<ActivitySnapshot> snapshot;
  int resumed = 0;
  int cleared = 0;
  int queueOpened = 0;

  void dispose() {
    live.dispose();
    snapshot.dispose();
  }
}
