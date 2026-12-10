// What Pi says when its session opens (L5, the owner 04-dic): its version, the
// SKILL.md files it loaded and, now and then, that a newer version exists.
// pi-acp sends it as an `agent_message_chunk` without an id and the plugin
// stores it as an ordinary `message` (`acp-m1`), so it reached the chat as
// if it were the agent's answer: a dump of paths. Here it is read strictly
// ([parseAgentStartupBanner]: anything else stays an answer) and shown
// folded under a title, its list one tap away.
library;

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../design/hicons.dart';
import '../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../theme/app_theme.dart';

/// Pi's start-up text, read.
final class AgentStartupBanner {
  const AgentStartupBanner({
    required this.agent,
    required this.version,
    required this.sections,
    this.notes = const [],
  });

  /// As the agent names itself, capitalised («Pi»).
  final String agent;

  /// «v1.7.0».
  final String version;

  /// Each `## Heading` with its items; a skill is named by its folder.
  final Map<String, List<String>> sections;

  /// The lines after a later `---` (the newer-version notice), as sent.
  final List<String> notes;

  List<String> get skills => sections['Skills'] ?? const [];
}

final RegExp _head = RegExp(r'^pi (v\d+(?:\.\d+)+)[ \t]*\r?\n---[ \t]*\r?\n');
final RegExp _section = RegExp(r'^##\s+(\S.*)$');
final RegExp _rule = RegExp(r'^---\s*$');

/// [text] read as Pi's start-up text, or null when it is anything else (an
/// answer that happens to have a «## Skills» stays an answer): it must
/// open with «pi vX.Y.Z» over a `---`, list its skills under «## Skills»,
/// and hold nothing but headings, «- » items and, after another `---`,
/// notes.
AgentStartupBanner? parseAgentStartupBanner(String text) {
  final head = _head.firstMatch(text);
  if (head == null) return null;
  final sections = <String, List<String>>{};
  final notes = <String>[];
  List<String>? current;
  var inNotes = false;
  for (final raw in text.substring(head.end).split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (inNotes) {
      notes.add(line);
      continue;
    }
    if (_rule.hasMatch(line)) {
      inNotes = true;
      continue;
    }
    if (_section.firstMatch(line) case final match?) {
      current = sections.putIfAbsent(match.group(1)!.trim(), () => []);
      continue;
    }
    if (current == null || !line.startsWith('- ')) return null;
    current.add(_itemName(line.substring(2).trim()));
  }
  if (sections['Skills']?.isEmpty ?? true) return null;
  return AgentStartupBanner(
    agent: 'Pi',
    version: head.group(1)!,
    sections: sections,
    notes: notes,
  );
}

/// A path to a `SKILL.md` is its folder's name; any other item, its last
/// part.
String _itemName(String item) {
  final parts = item.split('/').where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return item;
  if (parts.length > 1 && parts.last.toUpperCase() == 'SKILL.MD') {
    return parts[parts.length - 2];
  }
  return parts.last;
}

/// [banner] folded under «Arranque de Pi v1.7.0 · 11 skills ⌄»; open, its
/// skills by name and its notes.
class AgentStartupBannerView extends StatefulWidget {
  const AgentStartupBannerView({required this.banner, super.key});

  final AgentStartupBanner banner;

  @override
  State<AgentStartupBannerView> createState() => _AgentStartupBannerViewState();
}

class _AgentStartupBannerViewState extends State<AgentStartupBannerView> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final banner = widget.banner;
    final style = HermesType.support.copyWith(color: colors.textSecondary);
    final title = [
      s.l5StartupTitle(banner.agent, banner.version),
      s.l5StartupSkills(banner.skills.length),
    ].join(' · ');
    return Padding(
      key: const ValueKey('agent-startup-banner'),
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: _open,
            child: InkWell(
              key: const ValueKey('agent-startup-banner-toggle'),
              borderRadius: BorderRadius.circular(HermesRadius.control),
              onTap: () => setState(() => _open = !_open),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: HermesSpace.tap),
                child: Row(
                  children: [
                    Icon(
                      HIcons.rocket_launch_outlined,
                      size: HermesSpace.x4,
                      color: colors.textSecondary,
                    ),
                    const SizedBox(width: HermesSpace.x2),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Icon(
                      _open
                          ? HIcons.expand_less_rounded
                          : HIcons.expand_more_rounded,
                      size: HermesSpace.x4,
                      color: colors.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_open)
            Padding(
              key: const ValueKey('agent-startup-banner-list'),
              padding: const EdgeInsetsDirectional.only(
                start: HermesSpace.x6,
                bottom: HermesSpace.x1,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final MapEntry(key: heading, value: items)
                      in banner.sections.entries) ...[
                    // The skills are the title's; another list says its
                    // own heading.
                    if (heading != 'Skills')
                      Padding(
                        padding: const EdgeInsets.only(top: HermesSpace.x1),
                        child: Text(
                          heading,
                          style: style.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                    for (final item in items) Text(item, style: style),
                  ],
                  for (final note in banner.notes)
                    Padding(
                      padding: const EdgeInsets.only(top: HermesSpace.x1),
                      child: Text(note, style: style),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
