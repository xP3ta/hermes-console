import 'package:hermes_android/core/design/hicons.dart';
import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../design/content.dart' show HermesToggleRow;
import '../../models/chat_preferences.dart' show ChatPreferenceToggle;
import '../../services/chat_display_prefs.dart';
import '../../theme/app_theme.dart';
import '../../theme/hermes_tokens.dart';
import '../chat_event_cards.dart';

/// The rows of a tool unit the chat shows: all of them, or, with tool calls
/// hidden ([ChatDisplayFilters.showToolCalls] off), only the approvals still
/// in it — a pending decision is never hidden.
List<ChatEventInfo> visibleToolUnitEvents(
  List<ChatEventInfo> events,
  ChatDisplayFilters filters,
) {
  if (filters.showToolCalls) return events;
  return [
    for (final event in events)
      if (event.kind == ChatEventKind.approval) event,
  ];
}

/// The steps of a reply's activity the chat shows: with tool calls hidden,
/// its thoughts only (tool and skill steps are the tools Hermes uses).
List<ChatTraceEvent> visibleTraceEvents(
  List<ChatTraceEvent> events,
  ChatDisplayFilters filters,
) {
  if (filters.showToolCalls) return events;
  return [
    for (final event in events)
      if (event.kind == ChatTraceEventKind.reasoning) event,
  ];
}

/// A run of tool calls and results between messages, as the chat's
/// [ChatDisplayScope] allows; nothing when all of it is hidden.
class ChatToolUnit extends StatelessWidget {
  const ChatToolUnit({required this.events, super.key});

  final List<ChatEventInfo> events;

  @override
  Widget build(BuildContext context) {
    final filters = ChatDisplayScope.of(context);
    // Shown (the default): exactly the group the chat drew before.
    if (filters.showToolCalls) return ToolActivityGroup(events: events);
    final shown = visibleToolUnitEvents(events, filters);
    if (shown.isEmpty) return const SizedBox.shrink();
    return ToolActivityGroup(events: shown);
  }
}

/// «Qué se muestra» of one chat: its tool calls and memory notes, each
/// following «En chats nuevos» until changed here. A change is this chat's
/// choice from then on ([onChanged] with on/off); «Como en chats nuevos»
/// gives every one back to the device-wide value ([onChanged] with inherit).
class ChatDisplaySheet extends StatefulWidget {
  const ChatDisplaySheet({
    required this.overrides,
    required this.onChanged,
    this.defaults,
    super.key,
  });

  final ChatDisplayOverrides overrides;
  final void Function(ChatDisplayCategory category, ChatPreferenceToggle value)
  onChanged;

  /// [ChatDisplayDefaults.shared] when null.
  final ChatDisplayDefaults? defaults;

  @override
  State<ChatDisplaySheet> createState() => _ChatDisplaySheetState();
}

class _ChatDisplaySheetState extends State<ChatDisplaySheet> {
  late ChatDisplayOverrides _overrides = widget.overrides;

  ChatDisplayDefaults get _defaults =>
      widget.defaults ?? ChatDisplayDefaults.shared;

  void _set(ChatDisplayCategory category, ChatPreferenceToggle value) {
    setState(() => _overrides = _overrides.withValue(category, value));
    widget.onChanged(category, value);
  }

  void _useDefaults() {
    for (final category in ChatDisplayCategory.values) {
      if (_overrides.of(category) != ChatPreferenceToggle.inherit) {
        _set(category, ChatPreferenceToggle.inherit);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final filters = ChatDisplayFilters.resolve(_defaults, _overrides);
    Widget toggle(
      ChatDisplayCategory category, {
      required IconData icon,
      required String title,
      required String subtitle,
    }) => HermesToggleRow(
      key: ValueKey('chat-display-${category.name}'),
      icon: icon,
      title: title,
      subtitle: subtitle,
      value: filters.show(category),
      onChanged: (value) => _set(
        category,
        value ? ChatPreferenceToggle.on : ChatPreferenceToggle.off,
      ),
    );
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(HermesSpace.x4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                s.chatDisplayTitle,
                style: HermesType.title.copyWith(color: colors.textPrimary),
              ),
            ),
            const SizedBox(height: HermesSpace.x1),
            Text(
              s.chatDisplayIntro,
              style: HermesType.support.copyWith(color: colors.textSecondary),
            ),
            const SizedBox(height: HermesSpace.x3),
            toggle(
              ChatDisplayCategory.toolCalls,
              icon: HIcons.build_outlined,
              title: s.chatDisplayToolCalls,
              subtitle: s.chatDisplayToolCallsDesc,
            ),
            toggle(
              ChatDisplayCategory.memoryUpdates,
              icon: HIcons.psychology_outlined,
              title: s.chatDisplayMemory,
              subtitle: s.chatDisplayMemoryDesc,
            ),
            if (!_overrides.isDefault) ...[
              const SizedBox(height: HermesSpace.x2),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  key: const ValueKey('chat-display-use-defaults'),
                  onPressed: _useDefaults,
                  child: Text(s.chatDisplayUseDefaults),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
