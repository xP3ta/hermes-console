// What the parts of a thread's screen share: its server, its controller and
// the actions that cross panes.
library;

import 'package:flutter/material.dart';

import '../../../models/connection.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import 'work_thread_controller.dart';

/// What is shown beside (or over) the thread.
/// The thread's panes. [git] is the chat's one «Cambios» on the thread's
/// copy (v31); [changes] the thread's own older tab (with «Guardar»).
enum WorkPane { changes, terminal, files, usage, git }

final class WorkScope {
  const WorkScope({
    required this.connection,
    required this.controller,
    required this.openPane,
    required this.openAgent,
    this.hub,
    this.reading,
  });

  /// True while the thread is reopened from the history to be read
  /// («Seguir aquí» sets it false). Null: never reopened so.
  final ValueNotifier<bool>? reading;

  final SavedConnection connection;
  final WorkThreadController controller;
  final ConsoleAgentsHub? hub;
  final void Function(BuildContext context, WorkPane pane) openPane;

  /// The conversation of one agent of the thread.
  final void Function(BuildContext context, String session) openAgent;

  WorkFeed get feed => controller.feed;
  Work? get work => controller.work;
  bool get readOnly => connection.readOnly || (reading?.value ?? false);
}
