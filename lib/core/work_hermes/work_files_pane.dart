// «Archivos» of a thread: the app's own file browser of the server, opened
// in the thread's folder. It talks to Hermes, so it lives outside
// `console_agents/`.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../console_agents/console_agents_work_models.dart';
import '../console_agents/ui/work/work_scope.dart';
import '../design/hicons.dart';
import '../design/tokens.dart' show HermesSpace, HermesType;
import '../models/connection.dart';
import '../services/tui_gateway_client.dart';
import '../theme/app_theme.dart';
import '../widgets/hermes_premium_ui.dart';
import '../widgets/workspace/workspace_files_panel.dart';

/// Test seam: the files of a server.
@visibleForTesting
TuiGatewayClient Function(SavedConnection connection)? debugWorkFilesGateway;

class WorkFilesPane extends StatefulWidget {
  const WorkFilesPane({required this.scope, required this.work, super.key});

  final WorkScope scope;
  final Work work;

  @override
  State<WorkFilesPane> createState() => _WorkFilesPaneState();
}

class _WorkFilesPaneState extends State<WorkFilesPane> {
  late final TuiGatewayClient _gateway =
      debugWorkFilesGateway?.call(widget.scope.connection) ??
      TuiGatewayClient(widget.scope.connection);

  @override
  void dispose() {
    unawaited(_gateway.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final folder = widget.work.gitPath;
    if (folder.isEmpty) {
      return Center(
        child: HermesEmptyState(
          icon: HIcons.folder_off_outlined,
          title: Strings.of(context).hilFiles,
          body: Strings.of(context).hilNotFound,
        ),
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            HermesSpace.x4,
            HermesSpace.x2,
            HermesSpace.x4,
            0,
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              folder,
              style: HermesType.mono.copyWith(
                color: Theme.of(context).hermes.textSecondary,
                fontSize: HermesType.supportSize,
              ),
            ),
          ),
        ),
        Expanded(
          child: ChatWorkspaceServerFiles(
            files: _gateway,
            writes: _gateway,
            root: folder,
            readOnlyConnection: widget.scope.readOnly,
          ),
        ),
      ],
    );
  }
}
