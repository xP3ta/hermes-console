import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/app_localizations.dart';
import '../browser/in_app_browser_policy.dart' show isBrowsableWebUri;
import '../browser/open_web_link.dart';
import '../design/hermes_design.dart';
import '../design/hicons.dart';
import '../services/link_opening_prefs.dart';
import '../theme/app_theme.dart';
import '../utils/responsive.dart';
import '../widgets/hermes_app_bar.dart';
import '../widgets/hermes_ui.dart' show HermesPrimaryButton;
import 'whats_new_entries.dart';

/// Abre un enlace de la ventana (el registro completo, un PR, una issue).
typedef WhatsNewLinkOpener = void Function(BuildContext context, Uri uri);

/// El único sitio por el que salen los enlaces de la ventana: el navegador
/// que elige el ajuste «Abrir los enlaces fuera» ([LinkOpeningPrefs], PR
/// #243): el del teléfono, o el de la app con vuelta a esta ventana.
void _openLink(BuildContext context, Uri uri) {
  if (LinkOpeningPrefs.openOutside) {
    if (isBrowsableWebUri(uri)) {
      unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
    }
    return;
  }
  openWebLinkInApp(context, uri, backLabel: Strings.of(context).whatsNewTitle);
}

/// «Novedades de esta versión» de [release] (por defecto la más nueva):
/// página entera en el móvil, hoja ancha centrada desde 600 dp (tablet, Fold
/// abierto). Se cierra con «Entendido» o atrás. No guarda ninguna marca: eso
/// es cosa de `WhatsNewLauncher`, así que reabrirla desde Acerca de no
/// cuenta como la vez tras actualizar.
Future<void> showWhatsNew(
  BuildContext context, {
  WhatsNewRelease? release,
  WhatsNewLinkOpener? openLink,
}) {
  final shown = release ?? whatsNewLatest;
  final open = openLink ?? _openLink;
  if (MediaQuery.sizeOf(context).width >= Responsive.tabletBreakpoint) {
    return showHermesSurface<void>(
      context: context,
      surfaceKey: const ValueKey('whats-new-surface'),
      maxWidth: Responsive.chatReadingWidth,
      maxHeightFactor: 0.9,
      builder: (context) =>
          WhatsNewView(release: shown, openLink: open, inSurface: true),
    );
  }
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (context) => Scaffold(
        key: const ValueKey('whats-new-page'),
        appBar: HermesAppBar(
          centerTitle: false,
          title: Text(
            Strings.of(context).whatsNewTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        body: SafeArea(
          top: false,
          child: WhatsNewView(release: shown, openLink: open),
        ),
      ),
    ),
  );
}

/// El contenido de la ventana: arriba el objetivo de la versión y «Cómo se
/// usa»; luego los destacados por temas (título en negrita y una frase), los
/// arreglos, las gracias a la comunidad y, siempre a la vista, «Entendido» y
/// «Ver el registro completo».
class WhatsNewView extends StatelessWidget {
  const WhatsNewView({
    super.key,
    required this.release,
    required this.openLink,
    this.inSurface = false,
  });

  final WhatsNewRelease release;
  final WhatsNewLinkOpener openLink;

  /// Dentro de la hoja ancha: cabecera de la hoja y alto según el contenido.
  final bool inSurface;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final heading = s.whatsNewHeading(release.version);
    final children = <Widget>[
      // La introducción va con la lista, también en la hoja ancha: con texto
      // grande se desplaza en vez de comerse la cabecera.
      if (!inSurface) ...[
        Text(
          heading,
          style: HermesType.display.copyWith(color: colors.textPrimary),
        ),
        const SizedBox(height: HermesSpace.x2),
      ],
      Text(
        s.whatsNewIntro,
        style: HermesType.text.copyWith(color: colors.textSecondary),
      ),
      const SizedBox(height: HermesSpace.x4),
      HermesListGroup(
        children: [
          _Entry(
            key: const ValueKey('whats-new-how-to'),
            title: s.whatsNewHowToTitle,
            text: s.whatsNewHowToBody,
          ),
        ],
      ),
      for (final topic in WhatsNewTopic.values)
        if (release.highlights.any((h) => h.topic == topic)) ...[
          HermesSectionHeader(whatsNewTopicLabel(s, topic)),
          HermesListGroup(
            dividerIndent: HermesSpace.rowDividerIndent,
            children: [
              for (final h in release.highlights)
                if (h.topic == topic)
                  _Entry(
                    key: ValueKey('whats-new-highlight-${h.text.name}'),
                    icon: _highlightIcon(h.text),
                    title: whatsNewCopy(s, h.title),
                    text: whatsNewCopy(s, h.text),
                  ),
            ],
          ),
        ],
      if (release.fixes.isNotEmpty) ...[
        HermesSectionHeader(s.whatsNewFixesHeader),
        HermesListGroup(
          dividerIndent: HermesSpace.rowDividerIndent,
          children: [
            for (final fix in release.fixes)
              _Line(
                icon: HIcons.check_circle_outline,
                text: whatsNewCopy(s, fix),
              ),
          ],
        ),
      ],
      if (release.shippedCredits.isNotEmpty) ...[
        HermesSectionHeader(s.whatsNewCommunityHeader),
        HermesListGroup(
          children: [
            for (final credit in release.shippedCredits)
              HermesListRow(
                key: ValueKey('whats-new-credit-${credit.numbers.first}'),
                icon: HIcons.favorite_rounded,
                title: credit.author,
                subtitle: [
                  whatsNewCopy(s, credit.text),
                  [
                    if (credit.pr case final pr?) s.whatsNewCreditPr('$pr'),
                    if (credit.issue case final issue?)
                      s.whatsNewCreditIssue('$issue'),
                  ].join(' · '),
                ].join('\n'),
                subtitleMaxLines: 8,
                trailing: Icon(
                  HIcons.open_in_new,
                  size: 18,
                  color: colors.textDisabled,
                ),
                onTap: () => openLink(context, credit.url),
              ),
          ],
        ),
      ],
    ];
    final footer = Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.pageH,
        HermesSpace.x2,
        HermesSpace.pageH,
        HermesSpace.x3,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HermesPrimaryButton(
            key: const ValueKey('whats-new-done'),
            label: s.whatsNewDone,
            onTap: () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(height: HermesSpace.x1),
          TextButton(
            key: const ValueKey('whats-new-full-log'),
            onPressed: () => openLink(context, Uri.parse(kWhatsNewFullLogUrl)),
            child: Text(
              s.whatsNewFullLog,
              textAlign: TextAlign.center,
              style: HermesType.text.copyWith(color: colors.accentText),
            ),
          ),
        ],
      ),
    );
    if (inSurface) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HermesSurfaceHeader(title: heading),
          Flexible(
            child: ListView(
              key: const ValueKey('whats-new-list'),
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(
                HermesSpace.x4,
                HermesSpace.x2,
                HermesSpace.x4,
                HermesSpace.x2,
              ),
              children: children,
            ),
          ),
          footer,
        ],
      );
    }
    return Column(
      children: [
        Expanded(
          child: HermesFadedEnd(
            child: ListView(
              key: const ValueKey('whats-new-list'),
              clipBehavior: hermesUnderHeader,
              padding: const EdgeInsets.fromLTRB(
                HermesSpace.pageH,
                HermesSpace.pageTop,
                HermesSpace.pageH,
                HermesSpace.pageBottom,
              ),
              children: children,
            ),
          ),
        ),
        footer,
      ],
    );
  }
}

/// Una novedad: icono monocromo del tema, título en negrita y debajo su frase
/// en gris. Sin cortar: con texto grande crece hacia abajo. Sin icono, el
/// bloque «Cómo se usa».
class _Entry extends StatelessWidget {
  const _Entry({super.key, required this.title, required this.text, this.icon});

  final IconData? icon;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final icon = this.icon;
    // Una sola parada de TalkBack: el título y su frase juntos.
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HermesSpace.rowH,
          vertical: HermesSpace.rowV,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (icon != null) ...[
              Icon(icon, size: _iconSize, color: colors.textSecondary),
              const SizedBox(width: HermesSpace.rowIconGap),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: HermesType.body.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: HermesSpace.x1),
                  Text(
                    text,
                    style: HermesType.text.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// El tamaño de los iconos de la ventana, el mismo que el de las filas.
const double _iconSize = 20;

/// Una frase con su icono, sin cortar: con texto grande crece hacia abajo.
class _Line extends StatelessWidget {
  const _Line({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: HermesSpace.rowH,
        vertical: HermesSpace.rowV,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: _iconSize, color: colors.textSecondary),
          const SizedBox(width: HermesSpace.rowIconGap),
          Expanded(
            child: Text(
              text,
              style: HermesType.text.copyWith(color: colors.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}

/// El icono de cada destacado: de línea, del tema, sin color propio.
IconData _highlightIcon(WhatsNewText text) => switch (text) {
  WhatsNewText.chatFolderBranch => HIcons.folder_open_outlined,
  WhatsNewText.chatBetweenMessages => HIcons.visibility_outlined,
  WhatsNewText.conversationsUnread => HIcons.mark_email_unread_outlined,
  WhatsNewText.changesLastTurn => HIcons.difference_outlined,
  WhatsNewText.threadsAgents => HIcons.smart_toy_outlined,
  WhatsNewText.threadsRooms => HIcons.groups_outlined,
  WhatsNewText.threadsProjects => HIcons.folder_copy_outlined,
  WhatsNewText.notificationsWholeMessage => HIcons.notifications_none,
  WhatsNewText.lookNavigationBar => HIcons.palette_outlined,
  WhatsNewText.settingsGatewaySsh => HIcons.terminal_outlined,
  _ => HIcons.chat_bubble_outline,
};

String whatsNewTopicLabel(Strings s, WhatsNewTopic topic) => switch (topic) {
  WhatsNewTopic.chat => s.whatsNewTopicChat,
  WhatsNewTopic.conversations => s.whatsNewTopicConversations,
  WhatsNewTopic.changes => s.whatsNewTopicChanges,
  WhatsNewTopic.threadsAgents => s.whatsNewTopicThreadsAgents,
  WhatsNewTopic.notifications => s.whatsNewTopicNotifications,
  WhatsNewTopic.look => s.whatsNewTopicLook,
  WhatsNewTopic.settings => s.whatsNewTopicSettings,
};

String whatsNewCopy(Strings s, WhatsNewText text) => switch (text) {
  WhatsNewText.chatFolderBranch => s.whatsNew150ChatFolderBranch,
  WhatsNewText.chatBetweenMessages => s.whatsNew150ChatBetweenMessages,
  WhatsNewText.conversationsUnread => s.whatsNew150ConversationsUnread,
  WhatsNewText.changesLastTurn => s.whatsNew150ChangesLastTurn,
  WhatsNewText.threadsRooms => s.whatsNew150ThreadsRooms,
  WhatsNewText.threadsAgents => s.whatsNew150ThreadsAgents,
  WhatsNewText.threadsProjects => s.whatsNew150ThreadsProjects,
  WhatsNewText.notificationsWholeMessage =>
    s.whatsNew150NotificationsWholeMessage,
  WhatsNewText.lookNavigationBar => s.whatsNew150LookNavigationBar,
  WhatsNewText.settingsGatewaySsh => s.whatsNew150SettingsGatewaySsh,
  WhatsNewText.chatFolderBranchTitle => s.whatsNew150ChatFolderBranchTitle,
  WhatsNewText.chatBetweenMessagesTitle =>
    s.whatsNew150ChatBetweenMessagesTitle,
  WhatsNewText.conversationsUnreadTitle =>
    s.whatsNew150ConversationsUnreadTitle,
  WhatsNewText.changesLastTurnTitle => s.whatsNew150ChangesLastTurnTitle,
  WhatsNewText.threadsAgentsTitle => s.whatsNew150ThreadsAgentsTitle,
  WhatsNewText.threadsRoomsTitle => s.whatsNew150ThreadsRoomsTitle,
  WhatsNewText.threadsProjectsTitle => s.whatsNew150ThreadsProjectsTitle,
  WhatsNewText.notificationsWholeMessageTitle =>
    s.whatsNew150NotificationsWholeMessageTitle,
  WhatsNewText.lookNavigationBarTitle => s.whatsNew150LookNavigationBarTitle,
  WhatsNewText.settingsGatewaySshTitle => s.whatsNew150SettingsGatewaySshTitle,
  WhatsNewText.fixSignInAgain => s.whatsNew150FixSignInAgain,
  WhatsNewText.fixLongCut => s.whatsNew150FixLongCut,
  WhatsNewText.fixReadingStays => s.whatsNew150FixReadingStays,
  WhatsNewText.fixLockScreenPrivacy => s.whatsNew150FixLockScreenPrivacy,
  WhatsNewText.creditLinksOutside => s.whatsNewCreditLinksOutside,
  WhatsNewText.creditSwipeArchive => s.whatsNewCreditSwipeArchive,
  WhatsNewText.creditArchivedDraft => s.whatsNewCreditArchivedDraft,
  WhatsNewText.creditFalseUnconfirmed => s.whatsNewCreditFalseUnconfirmed,
  WhatsNewText.creditHideStop => s.whatsNewCreditHideStop,
  WhatsNewText.creditNotificationPreview => s.whatsNewCreditNotificationPreview,
  WhatsNewText.creditNavigationBar => s.whatsNewCreditNavigationBar,
  WhatsNewText.creditCronRoom => s.whatsNewCreditCronRoom,
};
