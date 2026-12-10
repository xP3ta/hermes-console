// The header of an agent thread in the language of Hermes' chat (R10 of
// the 14054 audit), instead of a Material AppBar. barra-1463 tramo 12
// (the owner): the chat's header of tramo 11, no title pill:
//
//   (‹)        Arreglar tests        (⚙ >_ ✎)
library;

import 'package:flutter/material.dart';

import '../../design/hicons.dart';
import '../../widgets/floating_chat_header.dart'
    show ChatHeaderTitleRow, FloatingHeaderButton;

class AgentThreadHeader extends StatelessWidget {
  const AgentThreadHeader({
    required this.title,
    required this.subtitle,
    this.actions = const [],
    super.key,
  });

  final String title;
  final String subtitle;

  /// Round buttons on the right (model, commands, rename).
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final navigator = Navigator.of(context);
    // barra-1463 tramo 12 (the owner): the chat's header of tramo 11. A capsule
    // with back, a capsule with this thread's actions, and the title in
    // plain text, centred, one line; no pill. The subtitle the pill carried
    // (agent · folder · state) is said to a screen reader with the title.
    return SafeArea(
      bottom: false,
      child: Semantics(
        key: const ValueKey('agent-thread-title'),
        container: true,
        label: subtitle.isEmpty ? null : subtitle,
        child: ChatHeaderTitleRow(
          title: title,
          leading: navigator.canPop()
              ? FloatingHeaderButton(
                  key: const ValueKey('agent-thread-back'),
                  icon: HIcons.arrow_back_rounded,
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  onPressed: () => navigator.maybePop(),
                )
              : null,
          trailing: actions,
        ),
      ),
    );
  }
}
