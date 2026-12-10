// What a card to change files says of each file (PROTOCOL §10.26,
// `cards_diff`): its path, a warning when it goes outside the thread's
// folder or a link takes it elsewhere, why a change is not shown, the marks
// of a hidden secret or a cut diff, and «Ver cambio» with the diff in the Git
// screen's own view. Everything here is the agent's text: plain text only,
// never Markdown, links or anything that runs.
library;

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../design/hicons.dart';
import '../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../models/git_review.dart';
import '../../screens/git_review_screen.dart' show GitDiffView;
import '../../theme/app_theme.dart';
import '../../widgets/hermes_app_bar.dart';
import '../console_agents_models.dart';

/// The diff of a card as the Git screen draws it. The plugin's hunks
/// (`@@ -a[,b] +c[,d] @@`, lines starting with space, `-` or `+`); any
/// other line (Codex's headers, `\ No newline…`) is kept as written.
GitReviewDiff agentCardDiff(String raw) {
  final header = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@');
  final lines = <GitDiffLine>[];
  var inHunk = false;
  var oldLine = 0;
  var newLine = 0;
  for (final line in raw.split('\n')) {
    if (lines.length >= kGitDiffMaxLines) {
      return GitReviewDiff(lines: List.unmodifiable(lines), tooLarge: true);
    }
    final hunk = header.firstMatch(line);
    if (hunk != null) {
      inHunk = true;
      oldLine = int.parse(hunk.group(1)!);
      newLine = int.parse(hunk.group(2)!);
      lines.add(GitDiffLine(GitDiffLineKind.hunk, line));
    } else if (inHunk && line.startsWith('+')) {
      lines.add(
        GitDiffLine(GitDiffLineKind.added, line.substring(1), number: newLine),
      );
      newLine++;
    } else if (inHunk && line.startsWith('-')) {
      lines.add(
        GitDiffLine(
          GitDiffLineKind.removed,
          line.substring(1),
          number: oldLine,
        ),
      );
      oldLine++;
    } else if (inHunk && line.startsWith(' ')) {
      lines.add(
        GitDiffLine(
          GitDiffLineKind.context,
          line.substring(1),
          number: newLine,
        ),
      );
      oldLine++;
      newLine++;
    } else {
      lines.add(GitDiffLine(GitDiffLineKind.note, line));
    }
  }
  return GitReviewDiff(lines: List.unmodifiable(lines));
}

/// The files of a change card: the first [folded] and, on a tap, all.
class AgentFileChanges extends StatefulWidget {
  const AgentFileChanges({required this.request, super.key});

  final AgentApprovalRequest request;

  /// Files shown before «Ver los N archivos».
  static const int folded = 3;

  @override
  State<AgentFileChanges> createState() => _AgentFileChangesState();
}

class _AgentFileChangesState extends State<AgentFileChanges> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final files = widget.request.files ?? const <AgentFileChange>[];
    final total = widget.request.filesTotal ?? files.length;
    final shown = _all ? files : files.take(AgentFileChanges.folded).toList();
    final missing = total - files.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final file in shown) _AgentFileRow(file: file),
        if (!_all && files.length > AgentFileChanges.folded)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const ValueKey('agent-approval-files-all'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(
                  Size(HermesSpace.tap, HermesSpace.tap),
                ),
              ),
              onPressed: () => setState(() => _all = true),
              child: Text(s.hilPermSeeAllFiles(files.length)),
            ),
          ),
        if (missing > 0)
          Padding(
            padding: const EdgeInsets.only(top: HermesSpace.x1),
            child: Text(
              s.hilPermFilesMore(missing),
              key: const ValueKey('agent-approval-files-more'),
              style: HermesType.support.copyWith(color: colors.warning),
            ),
          ),
      ],
    );
  }
}

class _AgentFileRow extends StatelessWidget {
  const _AgentFileRow({required this.file});

  final AgentFileChange file;

  String _kind(Strings s) => switch (file.kind) {
    'add' => s.hilPermKindAdd,
    'delete' => s.hilPermKindDelete,
    'rename' => s.hilPermKindRename,
    'write' => s.hilPermKindWrite,
    _ => s.hilPermKindUpdate,
  };

  String? _omitted(Strings s) => switch (file.omitted) {
    null => null,
    'credential' => s.hilPermOmittedCredential,
    'binary' => s.hilPermOmittedBinary,
    'too_large' => s.hilPermOmittedTooLarge,
    _ => s.hilPermOmittedUnavailable,
  };

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final mono = HermesType.mono.copyWith(
      fontSize: HermesType.supportSize,
      color: colors.textPrimary,
    );
    final note = HermesType.support.copyWith(color: colors.textSecondary);
    final warn = HermesType.support.copyWith(color: colors.warning);
    final diff = file.diff;
    final warnings = <String>[
      if (file.outside) s.hilPermFileOutside,
      if (file.realPath case final real?) s.hilPermFileRealPath(real),
      if (file.movePath case final move?)
        file.moveOutside
            ? s.hilPermFileMoveOutside(move)
            : s.hilPermFileMove(move),
      if (file.pathTruncated) s.hilPermPathTruncated,
    ];
    final notes = <String>[
      ?_omitted(s),
      if (file.masked) s.hilPermMasked,
      if (file.truncated) s.hilPermDiffTruncated,
      if (file.replaceAll) s.hilPermReplaceAll,
    ];
    return Padding(
      key: ValueKey('agent-approval-file-${file.path}'),
      padding: const EdgeInsets.only(top: HermesSpace.x2),
      child: Container(
        padding: const EdgeInsets.fromLTRB(
          HermesSpace.x2,
          HermesSpace.x2,
          HermesSpace.x1,
          HermesSpace.x2,
        ),
        decoration: BoxDecoration(
          color: colors.background,
          borderRadius: BorderRadius.circular(HermesRadius.control),
          border: warnings.isEmpty
              ? null
              : Border.all(color: colors.warning.withValues(alpha: 0.7)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  file.outside || file.moveOutside || file.realPath != null
                      ? HIcons.warning_amber_rounded
                      : HIcons.description_outlined,
                  size: 16,
                  color: warnings.isEmpty
                      ? colors.textSecondary
                      : colors.warning,
                ),
                const SizedBox(width: HermesSpace.x2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectableText(file.path, style: mono),
                      Text(_kind(s), style: note),
                    ],
                  ),
                ),
                if (diff != null)
                  TextButton(
                    key: ValueKey('agent-approval-see-${file.path}'),
                    style: const ButtonStyle(
                      minimumSize: WidgetStatePropertyAll(
                        Size(HermesSpace.tap, HermesSpace.tap),
                      ),
                    ),
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => AgentFileDiffScreen(file: file),
                      ),
                    ),
                    child: Text(s.hilPermSeeChange),
                  ),
              ],
            ),
            for (final text in warnings)
              Padding(
                padding: const EdgeInsets.only(top: HermesSpace.x1),
                child: Text(text, style: warn),
              ),
            for (final text in notes)
              Padding(
                padding: const EdgeInsets.only(top: HermesSpace.x1),
                child: Text(text, style: note),
              ),
          ],
        ),
      ),
    );
  }
}

/// One file's change from a card, in the Git screen's diff view.
class AgentFileDiffScreen extends StatelessWidget {
  const AgentFileDiffScreen({required this.file, super.key});

  final AgentFileChange file;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final raw = file.diff ?? '';
    final diff = agentCardDiff(raw);
    final notes = [
      if (file.fragment) s.hilPermFragment,
      if (file.masked) s.hilPermMasked,
      if (file.truncated) s.hilPermDiffTruncated,
    ];
    return Scaffold(
      key: const ValueKey('agent-file-diff'),
      appBar: HermesAppBar(
        title: Text(file.path, overflow: TextOverflow.ellipsis),
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final note in notes)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  HermesSpace.x4,
                  HermesSpace.x1,
                  HermesSpace.x4,
                  0,
                ),
                child: Text(
                  note,
                  style: HermesType.support.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
            Expanded(
              child: raw.isEmpty
                  ? Center(child: Text(s.gitNoDiff))
                  : GitDiffView(
                      diff: diff,
                      path: file.path,
                      tooLargeNote: diff.tooLarge ? s.gitDiffTooLarge : null,
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
