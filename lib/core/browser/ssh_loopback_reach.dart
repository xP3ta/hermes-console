// The browser's way to a server's own loopback through the saved SSH profile,
// shared by the chat's browser and a thread's «Vista previa».
library;

import 'package:flutter/material.dart';

import '../../main.dart' show HermesAppState;
import '../services/ssh_session_service.dart' show SshSessionPhase;
import '../widgets/ssh_host_key_dialog.dart';
import 'browser_loopback_reach.dart';

/// A reach over the SSH profile of [connectionId]: the terminal's connection
/// while it is up, else one of the browser's own. Null without the app.
/// Callers offer it only when a profile exists.
BrowserLoopbackReach Function()? sshLoopbackReach(
  BuildContext context,
  String connectionId,
) {
  final app = context.findAncestorStateOfType<HermesAppState>();
  if (app == null) return null;
  return () => BrowserLoopbackReach.overSsh(
    live: () {
      final session = app.sshSessions.of(connectionId);
      return session?.phase.value == SshSessionPhase.ready
          ? session?.client
          : null;
    },
    connect: () => app.sshManager.connect(
      connectionId,
      onHostKey: (prompt) async =>
          context.mounted && await showSshHostKeyDialog(context, prompt),
    ),
  );
}
