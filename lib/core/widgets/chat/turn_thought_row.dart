import 'package:flutter/material.dart';

import '../../design/hicons.dart';
import '../../theme/app_theme.dart';
import '../../theme/hermes_tokens.dart';
import '../../utils/plain_preview.dart';
import '../chat_turn_activity.dart' show TurnReasoningQuote;
import 'live_motion.dart' show LiveBrain;

// L9 · el razonamiento plegado de T3 en el turno en vivo del chat de un
// perfil (el propietario, 04-dic: se añade lo de T3 sin quitar nada; coordinador,
// punto 2). T3 (vídeo del Fold, 04-dic 17:43): una fila gris de una línea,
// el cerebro, la primera línea del razonamiento y «⌄»; un toque lo abre.
//
// Lo de hoy sigue: la segunda línea «🧠 Pensando…» bajo «Trabajando», sin
// el fragmento en cursiva; y la lista abierta con sus «Pensó N s».

/// El último razonamiento del turno, plegado en una línea como T3.
class TurnThoughtRow extends StatefulWidget {
  const TurnThoughtRow({
    required this.id,
    required this.text,
    required this.running,
    super.key,
  });

  /// El razonamiento que enseña: otro id es otra fila, que nace cerrada.
  final String id;
  final String text;
  final bool running;

  @override
  State<TurnThoughtRow> createState() => _TurnThoughtRowState();
}

class _TurnThoughtRowState extends State<TurnThoughtRow> {
  var _open = false;

  @override
  void didUpdateWidget(TurnThoughtRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) _open = false;
  }

  /// Su primera línea con texto, sin Markdown.
  static String firstLine(String text) {
    for (final line in text.split('\n')) {
      final plain = plainPreview(line);
      if (plain.isNotEmpty) return plain;
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final line = firstLine(widget.text);
    if (line.isEmpty) return const SizedBox.shrink();
    return Column(
      key: const ValueKey('turn-thought-t3'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          label: line,
          excludeSemantics: true,
          child: InkWell(
            onTap: () => setState(() => _open = !_open),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: HermesSpace.tap),
              child: Row(
                children: [
                  LiveBrain(seconds: null, quiet: !widget.running),
                  const SizedBox(width: HermesSpace.x2),
                  Expanded(
                    child: Text(
                      line,
                      key: const ValueKey('turn-thought-t3-text'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: HermesType.support.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: HermesSpace.x2),
                  AnimatedRotation(
                    turns: _open ? .5 : 0,
                    duration: HermesMotion.duration(
                      context,
                      HermesMotion.fast,
                    ),
                    child: Icon(
                      HIcons.expand_more_rounded,
                      size: HermesSpace.x4,
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_open)
          TurnReasoningQuote(
            key: const ValueKey('turn-thought-t3-open'),
            text: widget.text,
            live: widget.running,
            lines: 6,
          ),
      ],
    );
  }
}
