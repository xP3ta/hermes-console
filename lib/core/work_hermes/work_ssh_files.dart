// «Archivos» of a thread on an SSH computer (PROTOCOL §10.9, `work.files`,
// word `host_files`): the plugin reads that computer's folder with Hermes'
// own SSH file adapter and answers with the shapes of `/api/fs/list` and
// `/api/fs/read-text`, so the app's file browser (the one of «Archivos» on
// this server) shows it unchanged. Read only; nothing outside the thread's
// folder, and no credentials files (`outside_folder`).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../console_agents/console_agents_errors.dart';
import '../console_agents/console_agents_work_client.dart';
import '../console_agents/console_agents_work_models.dart';
import '../console_agents/ui/agents_texts.dart';
import '../console_agents/ui/work/work_scope.dart';
import '../console_agents/work_feed.dart';
import '../design/tokens.dart' show HermesSpace, HermesType;
import '../models/project_files.dart';
import '../services/desktop_control_gateway.dart';
import '../theme/app_theme.dart';
import '../widgets/artifact_viewer/artifact_viewer_screen.dart';
import '../screens/projects_center_screen.dart' show projectFailureText;
import '../widgets/hermes_notice.dart';
import '../widgets/projects/project_files_browser.dart';
import '../widgets/workspace/chat_workspace_host.dart'
    show ChatWorkspacePaneScope;

/// The browser's file surface, answered by `work.files` of one thread.
final class WorkSshFiles implements HermesProjectFilesGateway {
  WorkSshFiles(this.feed, this.work);

  final WorkFeed feed;
  final String work;

  @override
  bool get projectFilesKnownUnsupported => false;

  @override
  Future<ProjectDirectoryListing> listProjectDirectory(String path) async {
    final list = await feed.run((client) => client.listWorkFiles(work, path));
    return ProjectDirectoryListing(
      entries: [
        for (final entry in list.entries.take(projectFsListingLimit))
          ProjectFsEntry(
            name: entry.name,
            path: entry.path,
            isDirectory: entry.isDirectory,
          ),
      ],
      error: list.error,
    );
  }

  @override
  Future<ProjectFilePreview> readProjectFileText(String path) async {
    final read = await feed.run((client) => client.readWorkFile(work, path));
    return ProjectFilePreview(
      path: read.path.isEmpty ? path : read.path,
      text: read.text,
      binary: read.binary,
      truncated: read.truncated,
      byteSize: read.byteSize,
      mimeType: read.mimeType ?? '',
    );
  }

  /// The plugin reads text only: an image or a PDF there is described, not
  /// shown ([workOpenSshFile]).
  @override
  Future<Uint8List> readProjectFileBytes(String path) =>
      throw const DesktopControlFailure(DesktopControlFailureKind.unsupported);
}

/// Opens [entry] of a thread on an SSH computer: its text in the app's
/// viewer, where HTML and SVG are shown as source (nothing runs; there is no
/// live preview there); a binary file only says what it is.
Future<void> workOpenSshFile(
  BuildContext context,
  WorkSshFiles files,
  ProjectFsEntry entry,
) async {
  final s = Strings.of(context);
  final notice = HermesNotice.of(context);
  final navigator = Navigator.of(context);
  final WorkFileRead read;
  try {
    read = await files.feed.run(
      (client) => client.readWorkFile(files.work, entry.path),
    );
  } on Object catch (error) {
    if (!context.mounted) return;
    notice.showSnackBar(
      SnackBar(
        content: Text(
          error is ConsoleAgentsRpcException &&
                  error.reason == ConsoleAgentsRpcReason.refused
              ? s.pf1215FileTooLarge
              : AgentsTexts.of(context).error(error),
        ),
      ),
      kind: HermesNoticeKind.error,
    );
    return;
  }
  if (!context.mounted) return;
  if (read.binary) {
    notice.showSnackBar(
      SnackBar(content: Text(s.hilPFileBinary(entry.name, read.byteSize))),
    );
    return;
  }
  final bytes = Uint8List.fromList(utf8.encode(read.text));
  await navigator.push<void>(
    MaterialPageRoute<void>(
      builder: (_) => ArtifactViewerScreen(
        name: entry.name,
        mimeType: read.mimeType ?? 'text/plain',
        loadBytes: () async => bytes,
        sizeBytes: read.byteSize,
        sourcePath: read.path,
        allowActiveContent: false,
        allowShare: false,
        notice: read.truncated ? s.hilPFileTruncated : s.hilPFileNoPreview,
      ),
    ),
  );
}

/// The browser of a thread's folder on an SSH computer.
class WorkSshFilesPane extends StatefulWidget {
  const WorkSshFilesPane({required this.scope, required this.work, super.key});

  final WorkScope scope;
  final Work work;

  @override
  State<WorkSshFilesPane> createState() => _WorkSshFilesPaneState();
}

class _WorkSshFilesPaneState extends State<WorkSshFilesPane> {
  late final WorkSshFiles _files = WorkSshFiles(
    widget.scope.feed,
    widget.work.id,
  );
  late final ProjectFilesController _controller = ProjectFilesController(
    root: widget.work.gitPath,
    gateway: _files,
    readOnlyConnection: true,
  )..ensureStarted();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return ListView(
      key: const ValueKey('work-ssh-files-pane'),
      padding: const EdgeInsets.all(HermesSpace.x3),
      children: [
        Text(
          s.hilPFilesOn(
            widget.work.host.label.isNotEmpty
                ? widget.work.host.label
                : widget.work.host.id,
          ),
          style: HermesType.support.copyWith(color: colors.textSecondary),
        ),
        const SizedBox(height: HermesSpace.x2),
        ProjectFilesBrowser(
          controller: _controller,
          failureText: (error) => switch (error) {
            ConsoleAgentsRpcException() => AgentsTexts.of(context).error(error),
            _ => projectFailureText(error, s),
          },
          onOpenFile: (entry) => workOpenSshFile(context, _files, entry),
          showListSurface: !ChatWorkspacePaneScope.isInPane(context),
        ),
      ],
    );
  }
}
