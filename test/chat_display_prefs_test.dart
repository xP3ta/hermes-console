// What a chat shows between messages (official app 49 «In New Chats»: tool
// calls, memory updates; «Each chat can change these in its own settings.
// Chats you already changed keep their choice.»). The default changes nothing
// for anyone: everything stays shown.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/chat_preferences.dart';
import 'package:hermes_android/core/services/chat_display_prefs.dart';
import 'package:hermes_android/core/services/chat_preference_store.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_display_filter.dart';
import 'package:hermes_android/core/widgets/chat_event_cards.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _hidden = ChatDisplayFilters(
  showToolCalls: false,
  showMemoryUpdates: false,
);

ChatEventInfo _call(String name) => ChatEventInfo.classify({
  'role': 'assistant',
  'content': '',
  'tool_calls': [
    {
      'id': 'c-$name',
      'function': {'name': name, 'arguments': '{}'},
    },
  ],
});

ChatEventInfo _result(String name) => ChatEventInfo.classify({
  'role': 'tool',
  'tool_name': name,
  'content': '{"ok":true}',
});

final ChatEventInfo _approval = ChatEventInfo.classify({
  'role': 'tool',
  'content': '{"status":"pending_approval"}',
});

ChatTraceEvent _step(String id, ChatTraceEventKind kind) => ChatTraceEvent(
  id: id,
  label: id,
  status: 'completed',
  kind: kind,
);

Widget _host(Widget child, {ChatDisplayFilters? filters}) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.hermesRedDark,
  home: Scaffold(
    body: filters == null
        ? child
        : ChatDisplayScope(filters: filters, child: child),
  ),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => ChatDisplayDefaults.debugUse(null));

  group('defaults', () {
    test('a device that never chose shows everything', () async {
      final defaults = await ChatDisplayDefaults.load();
      for (final category in ChatDisplayCategory.values) {
        expect(defaults.show(category), isTrue, reason: category.name);
      }
      expect(
        ChatDisplayFilters.resolve(defaults, const ChatDisplayOverrides()),
        ChatDisplayFilters.all,
      );
    });

    test('a choice is kept across loads and notifies', () async {
      final defaults = await ChatDisplayDefaults.load();
      var notified = 0;
      defaults.addListener(() => notified++);
      await defaults.setShow(ChatDisplayCategory.toolCalls, false);
      expect(notified, 1);
      final again = await ChatDisplayDefaults.load();
      expect(again.show(ChatDisplayCategory.toolCalls), isFalse);
      expect(again.show(ChatDisplayCategory.memoryUpdates), isTrue);
    });
  });

  group('a chat and «In new chats»', () {
    test('an unchanged chat follows the device-wide value live', () async {
      final defaults = await ChatDisplayDefaults.load();
      const mine = ChatDisplayOverrides();
      expect(
        ChatDisplayFilters.resolve(defaults, mine).showToolCalls,
        isTrue,
      );
      await defaults.setShow(ChatDisplayCategory.toolCalls, false);
      expect(
        ChatDisplayFilters.resolve(defaults, mine).showToolCalls,
        isFalse,
      );
    });

    test('a chat already changed keeps its choice', () async {
      final defaults = await ChatDisplayDefaults.load();
      final mine = const ChatDisplayOverrides().withValue(
        ChatDisplayCategory.toolCalls,
        ChatPreferenceToggle.on,
      );
      await defaults.setShow(ChatDisplayCategory.toolCalls, false);
      expect(
        ChatDisplayFilters.resolve(defaults, mine).showToolCalls,
        isTrue,
      );
      final off = mine.withValue(
        ChatDisplayCategory.memoryUpdates,
        ChatPreferenceToggle.off,
      );
      await defaults.setShow(ChatDisplayCategory.toolCalls, true);
      final filters = ChatDisplayFilters.resolve(defaults, off);
      expect(filters.showToolCalls, isTrue);
      expect(filters.showMemoryUpdates, isFalse);
    });
  });

  group('per-chat store', () {
    test('round trip, isolation and removal when back to default', () async {
      final prefs = await SharedPreferences.getInstance();
      final store = ChatDisplayOverrideStore(prefs);
      final value = const ChatDisplayOverrides().withValue(
        ChatDisplayCategory.toolCalls,
        ChatPreferenceToggle.off,
      );
      await store.save(
        connectionId: 'conn-a',
        logicalSessionId: 'chat-1',
        value: value,
      );
      expect(
        store.load(connectionId: 'conn-a', logicalSessionId: 'chat-1'),
        value,
      );
      expect(
        store.load(connectionId: 'conn-b', logicalSessionId: 'chat-1'),
        const ChatDisplayOverrides(),
      );
      expect(
        store.load(connectionId: 'conn-a', logicalSessionId: 'chat-2'),
        const ChatDisplayOverrides(),
      );
      await store.save(
        connectionId: 'conn-a',
        logicalSessionId: 'chat-1',
        value: const ChatDisplayOverrides(),
      );
      expect(
        prefs.getKeys().where(
          (k) => k.startsWith(ChatDisplayOverrideStore.prefix),
        ),
        isEmpty,
      );
    });

    test('an unknown schema or a broken value reads as no choice', () async {
      SharedPreferences.setMockInitialValues({
        ChatDisplayOverrideStore.key('c', 's1'):
            '{"schema_version":2,"tool_calls":"off"}',
        ChatDisplayOverrideStore.key('c', 's2'): 'not json',
      });
      final store = ChatDisplayOverrideStore(
        await SharedPreferences.getInstance(),
      );
      expect(
        store.load(connectionId: 'c', logicalSessionId: 's1'),
        const ChatDisplayOverrides(),
      );
      expect(
        store.load(connectionId: 'c', logicalSessionId: 's2'),
        const ChatDisplayOverrides(),
      );
    });

    test('the retired ChatPreferences cleanup (ADR-063) does not touch it', () async {
      final prefs = await SharedPreferences.getInstance();
      final value = const ChatDisplayOverrides().withValue(
        ChatDisplayCategory.memoryUpdates,
        ChatPreferenceToggle.off,
      );
      await ChatDisplayOverrideStore(
        prefs,
      ).save(connectionId: 'c', logicalSessionId: 's', value: value);
      await ChatPreferenceStore(
        prefs,
      ).clear(connectionId: 'c', logicalSessionId: 's');
      expect(
        ChatDisplayOverrideStore(
          prefs,
        ).load(connectionId: 'c', logicalSessionId: 's'),
        value,
      );
    });
  });

  group('what is filtered', () {
    test('by default every row and step is the same list', () {
      final unit = [_call('terminal'), _result('terminal'), _approval];
      expect(identical(visibleToolUnitEvents(unit, ChatDisplayFilters.all), unit), isTrue);
      final steps = [
        _step('t', ChatTraceEventKind.reasoning),
        _step('x', ChatTraceEventKind.tool),
      ];
      expect(
        identical(visibleTraceEvents(steps, ChatDisplayFilters.all), steps),
        isTrue,
      );
    });

    test('tool calls hidden: approvals stay, tool rows go', () {
      final unit = [_call('terminal'), _result('terminal'), _approval];
      final shown = visibleToolUnitEvents(unit, _hidden);
      expect(shown, [_approval]);
      expect(visibleToolUnitEvents([_call('memory')], _hidden), isEmpty);
    });

    test('tool calls hidden: thoughts stay, tool and skill steps go', () {
      final steps = [
        _step('thought', ChatTraceEventKind.reasoning),
        _step('terminal', ChatTraceEventKind.tool),
        _step('skill', ChatTraceEventKind.skill),
      ];
      expect(
        [for (final s in visibleTraceEvents(steps, _hidden)) s.id],
        ['thought'],
      );
    });
  });

  group('ChatToolUnit', () {
    testWidgets('outside a chat scope it is the activity group as before', (
      tester,
    ) async {
      await tester.pumpWidget(_host(ChatToolUnit(events: [_call('terminal')])));
      expect(find.byType(ToolActivityGroup), findsOneWidget);
    });

    testWidgets('hidden: nothing for tools, the approval for an approval', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(ChatToolUnit(events: [_call('terminal')]), filters: _hidden),
      );
      expect(find.byType(ToolActivityGroup), findsNothing);
      await tester.pumpWidget(
        _host(
          ChatToolUnit(events: [_call('terminal'), _approval]),
          filters: _hidden,
        ),
      );
      final group = tester.widget<ToolActivityGroup>(
        find.byType(ToolActivityGroup),
      );
      expect(group.events, [_approval]);
    });

    testWidgets('a change of the scope reaches a row already built', (
      tester,
    ) async {
      final row = ChatToolUnit(events: [_call('terminal')]);
      await tester.pumpWidget(_host(row, filters: ChatDisplayFilters.all));
      expect(find.byType(ToolActivityGroup), findsOneWidget);
      await tester.pumpWidget(_host(row, filters: _hidden));
      expect(find.byType(ToolActivityGroup), findsNothing);
    });
  });

  group('ChatDisplaySheet', () {
    testWidgets('switches show the effective value and record the choice', (
      tester,
    ) async {
      final defaults = await tester.runAsync(ChatDisplayDefaults.load);
      final changes = <(ChatDisplayCategory, ChatPreferenceToggle)>[];
      await tester.pumpWidget(
        _host(
          ChatDisplaySheet(
            defaults: defaults,
            overrides: const ChatDisplayOverrides(),
            onChanged: (category, value) => changes.add((category, value)),
          ),
        ),
      );
      final strings = Strings.of(tester.element(find.byType(ChatDisplaySheet)));
      expect(find.text(strings.chatDisplayTitle), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat-display-use-defaults')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('chat-display-toolCalls')));
      await tester.pump();
      expect(changes, [
        (ChatDisplayCategory.toolCalls, ChatPreferenceToggle.off),
      ]);
      // Changed here: it can be given back to «In new chats».
      await tester.tap(
        find.byKey(const ValueKey('chat-display-use-defaults')),
      );
      await tester.pump();
      expect(changes.last, (
        ChatDisplayCategory.toolCalls,
        ChatPreferenceToggle.inherit,
      ));
      expect(
        find.byKey(const ValueKey('chat-display-use-defaults')),
        findsNothing,
      );
    });
  });
}
