// A command the person runs on the server (`login`, `install` of
// `agents.list`): selectable and copyable. The app never runs it.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../design/hicons.dart';
import '../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../theme/app_theme.dart';
import 'agents_texts.dart';

class AgentCommandBox extends StatelessWidget {
  const AgentCommandBox({
    required this.command,
    this.title,
    this.titleKey,
    this.warning = false,
    this.copyKey,
    this.padding = EdgeInsets.zero,
    super.key,
  });

  final String command;

  /// What to do with it.
  final String? title;
  final Key? titleKey;
  final bool warning;
  final Key? copyKey;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null) ...[
            Text(
              title!,
              key: titleKey,
              style: HermesType.support.copyWith(
                color: warning ? colors.warning : colors.textSecondary,
              ),
            ),
            const SizedBox(height: HermesSpace.x1),
          ],
          Container(
            padding: const EdgeInsets.only(left: HermesSpace.x3),
            decoration: BoxDecoration(
              color: colors.surfaceVariant,
              borderRadius: BorderRadius.circular(HermesRadius.control),
            ),
            child: Row(
              children: [
                Expanded(
                  child: SelectableText(
                    command,
                    style: HermesType.support.copyWith(
                      fontFamily: 'monospace',
                      color: colors.textPrimary,
                    ),
                  ),
                ),
                IconButton(
                  key: copyKey,
                  tooltip: t.copy,
                  icon: const Icon(HIcons.content_copy, size: 18),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: command));
                    if (!context.mounted) return;
                    ScaffoldMessenger.maybeOf(
                      context,
                    )?.showSnackBar(SnackBar(content: Text(t.copied)));
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
