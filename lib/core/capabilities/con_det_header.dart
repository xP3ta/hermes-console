// The head of a connector's or an MCP server's detail (mock v2 07): the
// mark, the name in the display size and one status line under it. The app
// bar keeps its own one-line title.
import 'package:flutter/material.dart';

import '../design/hermes_design.dart';
import '../theme/app_theme.dart';
import '../theme/connectors_tokens.dart';

class ConDetHeader extends StatelessWidget {
  const ConDetHeader({
    required this.mark,
    required this.name,
    required this.status,
    super.key,
  });

  /// The connector's logo, or a server's initial: [HermesConnectors.logo].
  final Widget mark;
  final String name;
  final Widget status;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x1,
        HermesSpace.x1,
        HermesSpace.x1,
        HermesSpace.x4,
      ),
      child: Row(
        children: [
          mark,
          const SizedBox(width: HermesSpace.x3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: HermesType.display.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                status,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A server with no brand of its own: the first letter of the name the user
/// gave it, in a hairline circle. The letter is the user's data, not a
/// stand-in for anyone's logo.
class ConDetInitial extends StatelessWidget {
  const ConDetInitial(this.name, {super.key});

  final String name;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final trimmed = name.trim();
    final letter = trimmed.isEmpty
        ? '?'
        : String.fromCharCode(trimmed.runes.first).toUpperCase();
    return ExcludeSemantics(
      child: Container(
        key: const ValueKey('con-det-initial'),
        width: HermesConnectors.logo,
        height: HermesConnectors.logo,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: HermesSurfaces.divider(colors)),
        ),
        child: Text(
          letter,
          style: HermesType.title.copyWith(color: colors.textSecondary),
        ),
      ),
    );
  }
}
