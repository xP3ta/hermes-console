import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_preferences.dart' show ChatPreferenceToggle;

/// What the chat shows between messages, as the official Hermes app's
/// «In New Chats» section (49, enum `Lew2;`: ToolCalls, Thinking,
/// RichToolCalls «Device actions», FoldedTurns, LinkPreviews, MemoryUpdates;
/// «Each chat can change these in its own settings. Chats you already changed
/// keep their choice.», dex `classes2.txt:117574-117767`, `:6032612-6032720`).
///
/// Console carries the two of them it has something to hide for:
/// * [ChatDisplayCategory.toolCalls]: the tools Hermes uses between messages
///   (tool rows and the tool and skill steps of a reply's activity). Pending
///   approvals stay: they wait for the user.
/// * [ChatDisplayCategory.memoryUpdates]: the note under a reply saying
///   Hermes saved something to its memory.
///
/// «Device actions» (calendar, health and other requests the official app
/// runs on the phone: `calendar.events`, `health.summary`,
/// `hermes.device.alarms`…) has no counterpart: Console runs no such
/// requests, so nothing would change.
///
/// Both are shown unless the user turns them off: the default changes nothing
/// for anyone (owner, 1.5.0). A chat that was never changed follows the
/// device-wide value live; a chat changed in its own settings keeps its
/// choice ([ChatDisplayOverrides]).
enum ChatDisplayCategory { toolCalls, memoryUpdates }

/// The device-wide «In new chats» values. Shown by default.
class ChatDisplayDefaults extends ChangeNotifier {
  ChatDisplayDefaults._(this._prefs)
    : _showToolCalls = _prefs?.getBool(toolCallsKey) ?? true,
      _showMemoryUpdates = _prefs?.getBool(memoryUpdatesKey) ?? true;

  static const String toolCallsKey = 'chat_new_show_tool_calls';
  static const String memoryUpdatesKey = 'chat_new_show_memory_updates';

  final SharedPreferences? _prefs;
  bool _showToolCalls;
  bool _showMemoryUpdates;

  static ChatDisplayDefaults? _shared;

  static ChatDisplayDefaults get shared =>
      _shared ??= ChatDisplayDefaults._(null);

  static Future<ChatDisplayDefaults> load([SharedPreferences? prefs]) async {
    final resolved = prefs ?? await SharedPreferences.getInstance();
    final store = ChatDisplayDefaults._(resolved);
    final previous = _shared;
    _shared = store;
    previous?.notifyListeners();
    return store;
  }

  @visibleForTesting
  static void debugUse(ChatDisplayDefaults? store) => _shared = store;

  bool show(ChatDisplayCategory category) => switch (category) {
    ChatDisplayCategory.toolCalls => _showToolCalls,
    ChatDisplayCategory.memoryUpdates => _showMemoryUpdates,
  };

  Future<void> setShow(ChatDisplayCategory category, bool value) async {
    if (show(category) == value) return;
    switch (category) {
      case ChatDisplayCategory.toolCalls:
        _showToolCalls = value;
      case ChatDisplayCategory.memoryUpdates:
        _showMemoryUpdates = value;
    }
    notifyListeners();
    await _prefs?.setBool(switch (category) {
      ChatDisplayCategory.toolCalls => toolCallsKey,
      ChatDisplayCategory.memoryUpdates => memoryUpdatesKey,
    }, value);
  }
}

/// A chat's own choices; [ChatPreferenceToggle.inherit] follows
/// [ChatDisplayDefaults].
@immutable
class ChatDisplayOverrides {
  static const int schemaVersion = 1;

  final ChatPreferenceToggle toolCalls;
  final ChatPreferenceToggle memoryUpdates;

  const ChatDisplayOverrides({
    this.toolCalls = ChatPreferenceToggle.inherit,
    this.memoryUpdates = ChatPreferenceToggle.inherit,
  });

  bool get isDefault =>
      toolCalls == ChatPreferenceToggle.inherit &&
      memoryUpdates == ChatPreferenceToggle.inherit;

  ChatPreferenceToggle of(ChatDisplayCategory category) => switch (category) {
    ChatDisplayCategory.toolCalls => toolCalls,
    ChatDisplayCategory.memoryUpdates => memoryUpdates,
  };

  ChatDisplayOverrides withValue(
    ChatDisplayCategory category,
    ChatPreferenceToggle value,
  ) => ChatDisplayOverrides(
    toolCalls: category == ChatDisplayCategory.toolCalls ? value : toolCalls,
    memoryUpdates: category == ChatDisplayCategory.memoryUpdates
        ? value
        : memoryUpdates,
  );

  Map<String, Object> toJson() => {
    'schema_version': schemaVersion,
    'tool_calls': toolCalls.name,
    'memory_updates': memoryUpdates.name,
  };

  factory ChatDisplayOverrides.fromJson(Map<String, Object?> json) {
    if (json['schema_version'] != schemaVersion) {
      return const ChatDisplayOverrides();
    }
    return ChatDisplayOverrides(
      toolCalls: ChatPreferenceToggle.parse(json['tool_calls']),
      memoryUpdates: ChatPreferenceToggle.parse(json['memory_updates']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ChatDisplayOverrides &&
      other.toolCalls == toolCalls &&
      other.memoryUpdates == memoryUpdates;

  @override
  int get hashCode => Object.hash(toolCalls, memoryUpdates);
}

/// What one chat shows now: its own choice, else the device-wide value.
@immutable
class ChatDisplayFilters {
  final bool showToolCalls;
  final bool showMemoryUpdates;

  const ChatDisplayFilters({
    this.showToolCalls = true,
    this.showMemoryUpdates = true,
  });

  /// Everything shown: what a chat looked like before these switches.
  static const ChatDisplayFilters all = ChatDisplayFilters();

  factory ChatDisplayFilters.resolve(
    ChatDisplayDefaults defaults,
    ChatDisplayOverrides overrides,
  ) {
    bool pick(ChatDisplayCategory category) =>
        switch (overrides.of(category)) {
          ChatPreferenceToggle.on => true,
          ChatPreferenceToggle.off => false,
          ChatPreferenceToggle.inherit => defaults.show(category),
        };
    return ChatDisplayFilters(
      showToolCalls: pick(ChatDisplayCategory.toolCalls),
      showMemoryUpdates: pick(ChatDisplayCategory.memoryUpdates),
    );
  }

  bool show(ChatDisplayCategory category) => switch (category) {
    ChatDisplayCategory.toolCalls => showToolCalls,
    ChatDisplayCategory.memoryUpdates => showMemoryUpdates,
  };

  @override
  bool operator ==(Object other) =>
      other is ChatDisplayFilters &&
      other.showToolCalls == showToolCalls &&
      other.showMemoryUpdates == showMemoryUpdates;

  @override
  int get hashCode => Object.hash(showToolCalls, showMemoryUpdates);
}

/// A chat's choices on this device, one key per connection and logical
/// conversation (its compaction lineage once known). Kept apart from
/// `ChatPreferenceStore`, whose overrides ADR-063 retired: these are always
/// on view and can be changed back in the chat's own settings.
class ChatDisplayOverrideStore {
  static const String prefix = 'chat_display_v1_';
  static const int _maxPayloadBytes = 512;

  final SharedPreferences _prefs;

  const ChatDisplayOverrideStore(this._prefs);

  ChatDisplayOverrides load({
    required String connectionId,
    required String logicalSessionId,
  }) {
    final raw = _prefs.getString(key(connectionId, logicalSessionId));
    if (raw == null || raw.isEmpty || utf8.encode(raw).length > _maxPayloadBytes) {
      return const ChatDisplayOverrides();
    }
    try {
      final value = jsonDecode(raw);
      if (value is! Map) return const ChatDisplayOverrides();
      return ChatDisplayOverrides.fromJson({
        for (final entry in value.entries)
          if (entry.key is String) entry.key as String: entry.value,
      });
    } on FormatException {
      return const ChatDisplayOverrides();
    }
  }

  Future<void> save({
    required String connectionId,
    required String logicalSessionId,
    required ChatDisplayOverrides value,
  }) async {
    final k = key(connectionId, logicalSessionId);
    if (value.isDefault) {
      await _prefs.remove(k);
      return;
    }
    await _prefs.setString(k, jsonEncode(value.toJson()));
  }

  static String key(String connectionId, String logicalSessionId) =>
      '$prefix${base64Url.encode(utf8.encode(connectionId))}_'
      '${base64Url.encode(utf8.encode(logicalSessionId))}';
}

/// Hands a chat's [ChatDisplayFilters] to the rows of its transcript.
/// Without one (any other screen) everything is shown.
class ChatDisplayScope extends InheritedWidget {
  const ChatDisplayScope({
    super.key,
    required this.filters,
    required super.child,
  });

  final ChatDisplayFilters filters;

  static ChatDisplayFilters of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatDisplayScope>()?.filters ??
      ChatDisplayFilters.all;

  @override
  bool updateShouldNotify(ChatDisplayScope oldWidget) =>
      filters != oldWidget.filters;
}
