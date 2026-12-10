// What the reviewer said of a thread, over its copy in the one «Cambios»
// panel (carril cambios r2, G1): moved from the thread's own view, which
// is gone. The verdict on one line and the summary as Markdown, folded to
// a few lines; a tap shows it all.
library;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import '../../../widgets/compact_markdown.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import 'work_texts.dart';
import 'work_widgets.dart' show AgentMark;

/// The reviewer's verdict and summary of [work]; nothing when it has none.
class WorkReviewCard extends StatefulWidget {
  const WorkReviewCard({required this.work, required this.feed, super.key});

  final Work work;
  final WorkFeed feed;

  @override
  State<WorkReviewCard> createState() => _WorkReviewCardState();
}

class _WorkReviewCardState extends State<WorkReviewCard> {
  bool _open = false;

  /// The reviewer's verdict on one line and its summary rendered as
  /// Markdown (no raw backticks), folded to a few lines; a tap shows it all.
  @override
  Widget build(BuildContext context) {
    final work = widget.work;
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    final review = work.review;
    final reviewer = work.reviewer;
    final verdict = switch (review?.verdict) {
      'ok' => s.hilVerdictOk,
      'changes' => s.hilVerdictChanges,
      'unclear' => s.hilVerdictUnclear,
      _ => null,
    };
    final summary = work.summary?.text.trim() ?? '';
    if (verdict == null && summary.isEmpty) return const SizedBox.shrink();
    final name = reviewer == null
        ? null
        : t.agentName(reviewer, widget.feed.agentLabel);
    const fontSize = 13.0;
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final markdown = CompactMarkdown(data: summary, fontSize: fontSize);
    return Container(
      key: const ValueKey('work-review'),
      margin: const EdgeInsets.only(bottom: HermesSpace.x2),
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x3,
        HermesSpace.x2,
        HermesSpace.x3,
        HermesSpace.x2,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceVariant,
        borderRadius: BorderRadius.circular(HermesRadius.card),
        border: Border.all(color: colors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (reviewer != null) ...[
                AgentMark(
                  agent: reviewer.agent,
                  mark: reviewer.mark,
                  label: name!,
                  size: 24,
                ),
                const SizedBox(width: HermesSpace.x2),
              ],
              Expanded(
                child: Text(
                  [
                    name != null ? s.hilReviewOf(name) : s.hilSummary,
                    ?verdict,
                  ].join(' · '),
                  key: const ValueKey('work-verdict'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: HermesType.support.copyWith(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (review?.verdict == 'ok')
                Padding(
                  padding: const EdgeInsets.only(left: HermesSpace.x2),
                  child: Icon(
                    HIcons.check_rounded,
                    size: 18,
                    color: colors.success,
                    semanticLabel: s.hilVerdictOk,
                  ),
                ),
            ],
          ),
          if (summary.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: HermesSpace.x1),
              child: InkWell(
                key: const ValueKey('work-review-summary'),
                borderRadius: BorderRadius.circular(HermesRadius.control),
                onTap: () => setState(() => _open = !_open),
                child: _open
                    ? markdown
                    : FoldedFadeBox(
                        maxHeight: fontSize * 1.45 * 3 * scale + 2,
                        child: markdown,
                      ),
              ),
            ),
        ],
      ),
    );
  }
}
