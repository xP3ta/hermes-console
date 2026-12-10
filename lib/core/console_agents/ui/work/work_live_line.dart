// A thread's live turn as T3 says it (v34; captura real-08;
// threadExecution.ts:845-871): «Trabajando 25 s» over a 1 dp line, then
// the step in hand in one line, «⌨ Ejecutando touch ⌄», with no card nor
// spinner. The capsule over the box never repeats it.
library;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesSpace;
import '../../../theme/app_theme.dart';
import '../../../widgets/activity_pill.dart' show ActivityTicker;
import 'work_texts.dart';

/// The size of the live lines' text and of their glyph.
const double _textSize = 14;
const double _glyph = 16;

/// «Trabajando 25 s» (its clock ticking) over a 1 dp line; [label] alone
/// with no start or while the agent waits ([waiting]).
class WorkLiveHead extends StatelessWidget {
  const WorkLiveHead({
    required this.label,
    this.startedAt,
    this.waiting = false,
    this.clock,
    super.key,
  });

  final String label;
  final DateTime? startedAt;
  final bool waiting;
  final DateTime Function()? clock;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final start = startedAt;
    return Container(
      key: const ValueKey('work-live-head'),
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.divider)),
      ),
      // v61 (the owner): centred, as the main chat's work pill.
      alignment: Alignment.center,
      child: ActivityTicker(
        active: start != null && !waiting,
        clock: clock,
        builder: (context, now) => Text(
          start == null || waiting
              ? label
              : s.hilAgtWorkingFor(t.duration(now.difference(start).inSeconds)),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: _textSize,
            color: colors.textSecondary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

/// «⌨ Ejecutando [command] ⌄»: the step in hand; a tap unfolds the turn's
/// steps ([open] turns the chevron).
class WorkRunningLine extends StatelessWidget {
  const WorkRunningLine({
    required this.command,
    required this.open,
    required this.onTap,
    this.said,
    this.icon = HIcons.terminal_rounded,
    super.key,
  });

  final String command;

  /// The whole line instead of «Ejecutando [command]» (v61: «Leyendo
  /// ficheros · 4», «Pensando · …»).
  final String? said;
  final IconData icon;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final text = said ?? Strings.of(context).hilPRunning(command);
    return Semantics(
      button: true,
      expanded: open,
      label: text,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        key: const ValueKey('work-running-line'),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: HermesSpace.tap),
          child: Row(
            children: [
              Icon(icon, size: _glyph, color: colors.textSecondary),
              const SizedBox(width: HermesSpace.x2),
              Expanded(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: _textSize,
                    color: colors.textSecondary,
                  ),
                ),
              ),
              AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: Duration.zero,
                child: Icon(
                  HIcons.expand_more_rounded,
                  size: _glyph,
                  color: colors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
