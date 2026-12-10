// The small pieces every Hilos screen shares: an agent's bare mark, the
// face of a thread, its status line, the amber number and the row of a list.
// Marks are bundled path data; nothing here asks the network for an icon.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import '../../../widgets/agent_mark_glyphs.dart';
import '../../../widgets/chat/work_provider_logos.dart';
import '../../../widgets/link_brand_icon.dart';
import '../../../widgets/mission_profile_avatar.dart';
import '../../../widgets/provider_logo.dart' show parseSvgPathData;
import '../../../widgets/provider_logo_glyphs_lobehub.dart'
    show providerLogoLobeGlyphPaths;
import '../../console_agents_work_models.dart';
import 'work_test_tally.dart';
import 'work_texts.dart';

/// The glyph of an agent: by its id, else by the `mark` file the service
/// names. Null: see [agentMakerGlyph], else the neutral glyph.
AgentMarkGlyph? agentMarkGlyph(String agent, [String mark = '']) {
  final byId = agentMarkGlyphs[agent];
  if (byId != null) return byId;
  if (mark.isEmpty) return null;
  for (final glyph in agentMarkGlyphs.values) {
    if ('${glyph.source}.svg' == mark) return glyph;
  }
  return null;
}

/// The maker's mark of an agent the lobe-icons agent set has no mark for,
/// from glyphs the app already ships with a recorded provenance: Kimi Code
/// is Moonshot AI's (`provider_logo_glyphs_lobehub.dart`, LobeHub Icons,
/// MIT; the app already shows it for Kimi models). Monochrome, in the
/// theme's ink. Null: no mark the app may draw.
AgentMarkGlyph? agentMakerGlyph(String agent, [String mark = '']) {
  if (agent != 'kimi' && mark != 'kimi-code.png') return null;
  return _moonshotGlyph;
}

final AgentMarkGlyph _moonshotGlyph = AgentMarkGlyph('lobehub-moonshot', [
  for (final d in providerLogoLobeGlyphPaths['moonshot']!) AgentMarkLayer(d),
], evenOdd: true);

/// The providers whose mark the app already ships for the work pill
/// (`work_provider_logos.dart`, T3 Tools, MIT; THIRD_PARTY_NOTICES.md) and
/// that have no glyph of their own above.
const Set<WorkProvider> _pillOnlyProviders = {
  WorkProvider.pi,
  WorkProvider.cursor,
  WorkProvider.grok,
  WorkProvider.fx,
  WorkProvider.muse,
};

/// The work pill's mark of an agent with neither glyph nor maker's mark
/// (Pi, Cursor, Grok, FX, Muse), drawn bare in that mark's own inks. Null:
/// none the app ships.
WorkLogo? agentPillLogo(String agent) {
  final provider = workProviderOf(agent);
  if (!_pillOnlyProviders.contains(provider)) return null;
  return workProviderLogos[provider];
}

/// Antigravity's mark (T3's PNG; ASSET_PROVENANCE.md).
const String antigravityMarkAsset = 'assets/agent_marks/antigravity.png';

/// What a mark fills of its square: the same area for every agent and
/// service, with no tile behind it.
const double workMarkGlyphScale = 0.75;

/// An agent's official mark, bare (no tile, no plate of Console's own): its
/// bundled glyph, its maker's, the work pill's mark for it, else a neutral
/// terminal glyph. Never letters standing in for a brand.
class AgentMark extends StatelessWidget {
  const AgentMark({
    required this.agent,
    required this.label,
    this.mark = '',
    this.size = 28,
    super.key,
  });

  final String agent;
  final String label;
  final String mark;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final inner = size * workMarkGlyphScale;
    if (agent == 'agy' || mark == 'antigravity-color.svg') {
      // Antigravity's official mark, in its own colours, as T3 draws it
      // (ProviderIcon.tsx:78-84); lobe-icons has none.
      return _BareMark(
        key: ValueKey('agent-mark-$agent'),
        label: label,
        size: size,
        child: Image.asset(
          antigravityMarkAsset,
          width: inner,
          height: inner,
          fit: BoxFit.contain,
        ),
      );
    }
    final glyph = agentMarkGlyph(agent, mark) ?? agentMakerGlyph(agent, mark);
    if (glyph == null) {
      if (agentPillLogo(agent) case final logo?) {
        // Ronda 150: the pill's own mark (Pi…), not the neutral glyph.
        return _BareMark(
          key: ValueKey('agent-mark-$agent'),
          label: label,
          size: size,
          child: CustomPaint(
            size: Size.square(inner),
            painter: WorkLogoPainter(
              logo,
              dark: Theme.of(context).brightness == Brightness.dark,
            ),
          ),
        );
      }
    }
    return _BareMark(
      key: ValueKey(
        glyph == null ? 'agent-neutral-$agent' : 'agent-mark-$agent',
      ),
      label: label,
      size: size,
      child: glyph == null
          ? Icon(
              HIcons.terminal_rounded,
              size: inner,
              color: colors.textSecondary,
            )
          : CustomPaint(
              size: Size.square(inner),
              painter: _AgentMarkPainter(glyph, colors.textPrimary),
            ),
    );
  }
}

/// A service a server or a thread uses (GitHub, Notion…): its bundled mark
/// in the theme's ink, bare like an agent's, or a neutral glyph.
class ServiceMark extends StatelessWidget {
  const ServiceMark({
    required this.slug,
    required this.label,
    this.size = 28,
    super.key,
  });

  final String slug;
  final String label;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final brand = serviceBrandSlug(slug);
    return _BareMark(
      key: brand == null ? ValueKey('service-neutral-$slug') : null,
      label: label,
      size: size,
      child: brand == null
          ? Icon(
              HIcons.device_hub_rounded,
              size: size * workMarkGlyphScale,
              color: colors.textSecondary,
            )
          : ServiceBrandIcon(
              slug: brand,
              size: size * workMarkGlyphScale,
              color: colors.textPrimary,
            ),
    );
  }
}

/// The square a mark takes in a row: the mark alone, centred, with nothing
/// painted behind it.
class _BareMark extends StatelessWidget {
  const _BareMark({
    required this.label,
    required this.size,
    required this.child,
    super.key,
  });

  final String label;
  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    image: true,
    child: ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: Center(child: child),
      ),
    ),
  );
}

final Map<String, List<ui.Path>> _markPaths = {};

class _AgentMarkPainter extends CustomPainter {
  _AgentMarkPainter(this.glyph, this.ink);

  final AgentMarkGlyph glyph;

  /// The theme's text colour, for a layer without a colour of its own.
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final paths = _markPaths.putIfAbsent(glyph.source, () {
      return [
        for (final layer in glyph.layers)
          parseSvgPathData(layer.d)
            ..fillType = glyph.evenOdd
                ? ui.PathFillType.evenOdd
                : ui.PathFillType.nonZero,
      ];
    });
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    for (var i = 0; i < paths.length; i++) {
      final layer = glyph.layers[i];
      final paint = Paint()..color = layer.color ?? ink;
      if (layer.gradient case final gradient?) {
        paint.shader = gradient.createShader(const Rect.fromLTWH(0, 0, 24, 24));
      }
      canvas.drawPath(paths[i], paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_AgentMarkPainter old) =>
      old.glyph != glyph || old.ink != ink;
}

/// The agents of a thread, side by side; more than [max] ends in «+N».
class AgentMarksRow extends StatelessWidget {
  const AgentMarksRow({
    required this.agents,
    this.nameOf,
    this.size = 22,
    this.max = 3,
    super.key,
  });

  final List<WorkAgent> agents;
  final AgentNameOf? nameOf;
  final double size;
  final int max;

  @override
  Widget build(BuildContext context) {
    final t = WorkTexts.of(context);
    final shown = agents.take(max).toList();
    final more = agents.length - shown.length;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < shown.length; i++) ...[
          if (i > 0) const SizedBox(width: HermesSpace.x1),
          AgentMark(
            agent: shown[i].agent,
            mark: shown[i].mark,
            label: t.agentName(shown[i], nameOf),
            size: size,
          ),
        ],
        if (more > 0) ...[
          const SizedBox(width: HermesSpace.x1),
          Text(
            '+$more',
            style: HermesType.support.copyWith(
              color: Theme.of(context).hermes.textSecondary,
            ),
          ),
        ],
      ],
    );
  }
}

/// Where a thread comes from, as a face: the issue's or error tracker's mark,
/// the bot that leads it, else its coder's mark.
class WorkFace extends StatelessWidget {
  const WorkFace({
    required this.work,
    required this.connectionId,
    this.nameOf,
    this.size = 36,
    super.key,
  });

  final Work work;
  final String connectionId;
  final AgentNameOf? nameOf;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final url = originBrandUrl(work.origin);
    if (url != null) {
      return Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colors.surfaceVariant.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(size * 0.28),
        ),
        child: LinkBrandIcon(
          url: url,
          color: colors.textPrimary,
          size: size * 0.55,
        ),
      );
    }
    final profile = work.createdBy.profile;
    if (work.createdBy.isBot && profile != null) {
      return MissionProfileAvatar(
        profileName: profile,
        hasAvatar: false,
        cache: null,
        connectionId: connectionId,
        size: size,
      );
    }
    final coder = work.coder;
    return AgentMark(
      agent: coder?.agent ?? '',
      mark: coder?.mark ?? '',
      label: WorkTexts.of(context).agentName(coder, nameOf),
      size: size,
    );
  }
}

/// The page whose mark stands for an origin (issue, Sentry, Linear).
String? originBrandUrl(WorkOrigin origin) {
  final url = origin.url ?? '';
  return switch (origin.kind) {
    'issue' => url.isEmpty ? 'https://github.com' : url,
    'sentry' => 'https://sentry.io',
    'linear' => 'https://linear.app',
    _ => null,
  };
}

Color workToneColor(HermesThemeColors colors, WorkTone tone) => switch (tone) {
  WorkTone.plain => colors.textSecondary,
  WorkTone.live => colors.accentText,
  WorkTone.attention => colors.warning,
  WorkTone.ready => colors.success,
  WorkTone.error => colors.error,
};

class WorkStatusLabel extends StatelessWidget {
  const WorkStatusLabel(this.line, {this.maxLines = 2, super.key});

  final WorkStatusLine line;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final color = workToneColor(Theme.of(context).hermes, line.tone);
    return Text.rich(
      TextSpan(
        children: [
          if (line.tone == WorkTone.live)
            TextSpan(
              text: '● ',
              style: TextStyle(color: color, fontSize: HermesType.captionSize),
              semanticsLabel: '',
            ),
          TextSpan(text: line.text),
        ],
      ),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: HermesType.support.copyWith(
        color: color,
        fontWeight: line.tone == WorkTone.attention
            ? FontWeight.w600
            : FontWeight.w400,
      ),
    );
  }
}

/// A button at the end of a row: at most this wide, so large text wraps
/// instead of pushing the row out of the screen.
class WorkRowAction extends StatelessWidget {
  const WorkRowAction({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 140),
    child: child,
  );
}

/// The amber number of things waiting for the owner. Nothing at zero.
class AmberCount extends StatelessWidget {
  const AmberCount(this.count, {this.size = 20, super.key});

  final int count;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    final colors = Theme.of(context).hermes;
    final text = count > 99 ? '99+' : '$count';
    final ink =
        ThemeData.estimateBrightnessForColor(colors.warning) == Brightness.dark
        ? Colors.white
        : Colors.black;
    return Semantics(
      label: Strings.of(context).hilBotNeeds(count),
      child: ExcludeSemantics(
        child: Container(
          constraints: BoxConstraints(minWidth: size, minHeight: size),
          padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x1),
          decoration: BoxDecoration(
            color: colors.warning,
            borderRadius: BorderRadius.circular(HermesRadius.tag),
          ),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Text(
              text,
              style: TextStyle(
                color: ink,
                fontSize: 11.5,
                height: 1.2,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One thread in a list: face, title, status and its agents. At least 56 dp
/// tall; the whole row opens it.
class WorkRow extends StatelessWidget {
  const WorkRow({
    required this.work,
    required this.connectionId,
    required this.onTap,
    this.nameOf,
    this.now,
    this.onLongPress,
    this.selected = false,
    this.home = false,
    this.indent = 0,
    super.key,
  });

  final Work work;
  final String connectionId;
  final AgentNameOf? nameOf;
  final DateTime? now;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selected;

  /// Home wording of the status.
  final bool home;

  /// Under its chat: indented with a line.
  final double indent;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final t = WorkTexts.of(context);
    final status = t.status(
      work,
      now: now ?? DateTime.now(),
      home: home,
      nameOf: nameOf,
    );
    final title = work.title.isEmpty ? work.projectName : work.title;
    Widget row = InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(HermesRadius.control),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: EdgeInsets.symmetric(
            // On Home the card already has its own inset.
            horizontal: home ? 0 : HermesSpace.x3,
            vertical: home ? HermesSpace.x1 : HermesSpace.x2,
          ),
          child: Row(
            children: [
              WorkFace(
                work: work,
                connectionId: connectionId,
                nameOf: nameOf,
                size: indent > 0 ? 28 : 36,
              ),
              const SizedBox(width: HermesSpace.x3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: home ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: HermesType.body.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    WorkStatusLabel(status, maxLines: home ? 1 : 2),
                  ],
                ),
              ),
              const SizedBox(width: HermesSpace.x2),
              AgentMarksRow(agents: work.agents, nameOf: nameOf, size: 20),
            ],
          ),
        ),
      ),
    );
    if (selected) {
      row = DecoratedBox(
        decoration: BoxDecoration(
          color: colors.accent.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(HermesRadius.control),
        ),
        child: row,
      );
    }
    if (indent > 0) {
      row = Padding(
        padding: EdgeInsets.only(left: indent),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: colors.divider, width: 2)),
          ),
          child: row,
        ),
      );
    }
    return Semantics(
      button: onTap != null,
      selected: selected,
      child: Material(type: MaterialType.transparency, child: row),
    );
  }
}

/// Under a finished thread's summary (mock f7): «3 de 3 pruebas» from the
/// server's count of the thread (`Work.tests`, §10.21) or, on a server that
/// does not count, from a test run this app saw ([tests]); and «Pedir
/// resumen» for a bot's thread (§10.12: a normal message to the bot's chat).
class WorkFinishedExtras extends StatelessWidget {
  const WorkFinishedExtras({
    required this.work,
    this.tests,
    this.onAskSummary,
    super.key,
  });

  final Work work;
  final WorkTestTally? tests;
  final VoidCallback? onAskSummary;

  @override
  Widget build(BuildContext context) {
    final server = work.tests;
    final tally = server == null
        ? tests
        : WorkTestTally.fromCount(server.count);
    if (tally == null && onAskSummary == null) return const SizedBox.shrink();
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return Padding(
      key: ValueKey('work-finished-extras-${work.id}'),
      padding: const EdgeInsets.only(top: HermesSpace.x1),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: HermesSpace.x2,
        children: [
          if (tally != null)
            Row(
              key: ValueKey('work-tests-${work.id}'),
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  tally.allPassed
                      ? HIcons.check_circle_outline_rounded
                      : HIcons.error_outline_rounded,
                  size: 18,
                  color: tally.allPassed ? colors.success : colors.warning,
                ),
                const SizedBox(width: HermesSpace.x1),
                Flexible(
                  child: Text(
                    workTestsText(s, tally),
                    style: HermesType.support.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          if (onAskSummary != null)
            TextButton(
              key: ValueKey('work-ask-summary-${work.id}'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(
                  Size(HermesSpace.tap, HermesSpace.tap),
                ),
              ),
              onPressed: onAskSummary,
              child: Text(s.hilAskSummary),
            ),
        ],
      ),
    );
  }
}

/// «3 de 3 pruebas», or «2 de 3 pruebas · 1 falla».
String workTestsText(Strings s, WorkTestTally tally) => tally.failed > 0
    ? s.hilGTestsFailing(tally.passed, tally.total, tally.failed)
    : s.hilCTests(tally.passed, tally.total);
