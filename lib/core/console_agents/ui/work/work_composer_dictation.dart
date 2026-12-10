// The thread's dictation microphone (auditoría C6): the same engine as the
// Room's and the SSH compose card (`VoiceRoomDictation`), drawn by the
// chat's own composer. T3 keeps the mic in the composer's row
// (ThreadComposer.tsx:855-1098).
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../../main.dart' show HermesAppState;
import '../../../bots/ui/room/room_dictation.dart';
import '../../../config/flavor.dart' show kVoiceRuntimeEnabled;
import '../../../models/connection.dart';
import '../../../widgets/chat/console_composer.dart'
    show ConsoleComposerDictation;

/// A dictation of its own for a thread on [connection], or null: no voice
/// runtime in this build, a read-only connection, or no app above (tests).
RoomDictation? workOwnDictation(
  BuildContext context,
  SavedConnection connection,
) {
  if (!kVoiceRuntimeEnabled || connection.readOnly) return null;
  final app = context.findAncestorStateOfType<HermesAppState>();
  if (app == null) return null;
  return VoiceRoomDictation(
    voice: app.voice,
    connection: connection,
    profile: app.connManager.activeProfileFor(connection.id),
  );
}

/// [dictation] as the composer's microphone: the take is written into
/// [text], after what was already there.
ConsoleComposerDictation workComposerDictation(
  BuildContext context,
  RoomDictation dictation,
  TextEditingController text,
) {
  return ConsoleComposerDictation(
    recording: dictation.recording,
    transcribing: dictation.transcribing,
    level: dictation.level,
    partial: dictation.partial,
    cancelEnabled: !dictation.transcribing,
    sendEnabled: false,
    onStart: () => unawaited(
      dictation.start(
        currentText: text.text,
        onText: (value) => text.value = TextEditingValue(
          text: value,
          selection: TextSelection.collapsed(offset: value.length),
        ),
        onFailure: (_) {
          // The Room's own notice for a dictation that could not start.
          final messenger = ScaffoldMessenger.maybeOf(context);
          messenger?.showSnackBar(
            SnackBar(content: Text(Strings.of(context).roomActionFailed)),
          );
        },
      ),
    ),
    onStop: () => unawaited(dictation.stop()),
    onCancel: () => unawaited(dictation.cancel()),
    onSend: () => unawaited(dictation.stop()),
  );
}
