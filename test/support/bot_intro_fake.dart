import 'dart:async';

import 'package:hermes_android/core/bots/state/bot_birth.dart';
import 'package:hermes_android/core/models/agent_profile.dart';
import 'package:hermes_android/core/models/desktop_session_config.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';

/// Records what the new-bot intro asks of the gateway, and fails on demand.
class FakeBotIntro implements HermesBotIntroGateway {
  final List<String> calls = [];

  /// Row the first lookup finds, and the one only a later lookup finds.
  String? existing;
  String? winner;
  bool needsModel = false;
  Object? checkError;
  Object? lookupError;
  Object? createError;
  Object? titleError;
  Object? submitError;
  Completer<void>? submitGate;
  var _lookups = 0;

  List<String> get submits => [
    for (final call in calls)
      if (call.startsWith('submit ')) call,
  ];

  @override
  Future<bool> botNeedsModel(String profile) async {
    if (checkError case final error?) throw error;
    return needsModel;
  }

  @override
  Future<AgentProfileSessionSummary?> findBotChatByTitle(String profile) async {
    calls.add('lookup $profile');
    if (lookupError case final error?) throw error;
    final id = _lookups++ == 0 ? existing : winner;
    return id == null
        ? null
        : AgentProfileSessionSummary.tryParse({'id': id, 'title': 'Bot Chat'});
  }

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmitConfigured({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    required DesktopSessionCreateConfig config,
  }) async {
    calls.add(
      'create $profile ${config.title} hidden=${config.hidden} '
      'follow=${config.followProfileConfig}',
    );
    if (createError case final error?) throw error;
    return DesktopSessionSnapshot.fromJson(
      const {'session_id': 'runtime-born', 'stored_session_id': 'stored-born'},
      requestedStoredSessionId: '',
      created: true,
      method: 'session.create',
    );
  }

  @override
  Future<String> setSessionTitle(String runtimeSessionId, String title) async {
    calls.add('title $runtimeSessionId $title');
    if (titleError case final error?) throw error;
    return title;
  }

  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) async {
    calls.add('submit $runtimeSessionId $text');
    if (submitGate case final gate?) await gate.future;
    if (submitError case final error?) throw error;
  }
}
