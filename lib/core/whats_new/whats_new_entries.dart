/// Datos de «Novedades de esta versión»: un resumen por versión, por temas,
/// para leer en el móvil. No es el CHANGELOG: este enlaza al registro
/// completo ([kWhatsNewFullLogUrl]).
///
/// Los textos son claves de l10n ([WhatsNewText], resueltas en
/// `whats_new_sheet.dart`); aquí solo van datos: versión, tema de cada
/// destacado, y autor y números de cada crédito.
library;

/// Repositorio público de Console (el mismo que enlaza el README).
const kWhatsNewRepoUrl = 'https://github.com/xP3ta/hermes-console';

/// «Ver el registro completo».
const kWhatsNewFullLogUrl = '$kWhatsNewRepoUrl/blob/main/CHANGELOG.md';

/// PR e issues de la comunidad que de verdad están en el árbol integrado.
///
/// La ÚNICA lista de lo entregado: la rellena quien integra cada PR. Un
/// crédito de [WhatsNewRelease.credits] solo se ve si su PR (o su issue, si
/// no tiene PR) está aquí; entonces todo número que nombre tiene que estar
/// también, y figurar en el CHANGELOG de su versión
/// (`test/whats_new/whats_new_entries_test.dart`).
///
/// En la rama integrada están todos: #233 y #235 ya estaban en la base 1.5.0;
/// #236 a #244 entran por los carriles de ajustes, notificaciones, chat y
/// salas, y el CHANGELOG de 1.5.0 los nombra.
const shippedPrs = <int>{233, 235, 236, 237, 238, 239, 240, 241, 242, 243, 244};

/// Temas en los que se agrupan los destacados, en este orden.
enum WhatsNewTopic {
  chat,
  conversations,
  changes,
  threadsAgents,
  notifications,
  look,
  settings,
}

/// Cada frase de la ventana: una clave de l10n.
enum WhatsNewText {
  // 1.5.0, destacados.
  chatFolderBranch,
  chatBetweenMessages,
  conversationsUnread,
  changesLastTurn,
  threadsRooms,
  threadsAgents,
  threadsProjects,
  notificationsWholeMessage,
  lookNavigationBar,
  settingsGatewaySsh,
  // 1.5.0, el título corto de cada destacado.
  chatFolderBranchTitle,
  chatBetweenMessagesTitle,
  conversationsUnreadTitle,
  changesLastTurnTitle,
  threadsAgentsTitle,
  threadsRoomsTitle,
  threadsProjectsTitle,
  notificationsWholeMessageTitle,
  lookNavigationBarTitle,
  settingsGatewaySshTitle,
  // 1.5.0, arreglos.
  fixSignInAgain,
  fixLongCut,
  fixReadingStays,
  fixLockScreenPrivacy,
  // Créditos.
  creditLinksOutside,
  creditSwipeArchive,
  creditArchivedDraft,
  creditFalseUnconfirmed,
  creditHideStop,
  creditNotificationPreview,
  creditNavigationBar,
  creditCronRoom,
}

/// Una novedad: título corto en negrita y, debajo, una frase que dice para
/// qué sirve.
class WhatsNewHighlight {
  const WhatsNewHighlight(
    this.topic, {
    required this.title,
    required this.text,
  });

  final WhatsNewTopic topic;
  final WhatsNewText title;
  final WhatsNewText text;
}

/// Gracias a quien abrió un PR o una issue.
class WhatsNewCredit {
  const WhatsNewCredit({
    required this.author,
    required this.text,
    this.pr,
    this.issue,
  }) : assert(pr != null || issue != null);

  /// Usuario de GitHub, tal cual.
  final String author;
  final WhatsNewText text;
  final int? pr;

  /// La issue que abrió o que cierra el PR.
  final int? issue;

  /// Todos los números que nombra, el PR primero.
  List<int> get numbers => [?pr, ?issue];

  /// El PR, o la issue si no hay PR.
  Uri get url => Uri.parse(
    pr != null
        ? '$kWhatsNewRepoUrl/pull/$pr'
        : '$kWhatsNewRepoUrl/issues/$issue',
  );

  bool get shipped => shippedPrs.contains(pr ?? issue);
}

class WhatsNewRelease {
  const WhatsNewRelease({
    required this.version,
    required this.highlights,
    required this.fixes,
    required this.credits,
  });

  /// versionName, sin build ni sufijo de QA.
  final String version;
  final List<WhatsNewHighlight> highlights;
  final List<WhatsNewText> fixes;

  /// Todos los candidatos; la ventana enseña [shippedCredits].
  final List<WhatsNewCredit> credits;

  List<WhatsNewCredit> get shippedCredits => [
    for (final credit in credits)
      if (credit.shipped) credit,
  ];
}

/// Una entrada por versión, la más nueva primero.
const whatsNewReleases = <WhatsNewRelease>[
  WhatsNewRelease(
    version: '1.5.0',
    // «Hilos y agentes» abre con los agentes: es el enfoque de la versión.
    highlights: [
      WhatsNewHighlight(
        WhatsNewTopic.chat,
        title: WhatsNewText.chatFolderBranchTitle,
        text: WhatsNewText.chatFolderBranch,
      ),
      WhatsNewHighlight(
        WhatsNewTopic.chat,
        title: WhatsNewText.chatBetweenMessagesTitle,
        text: WhatsNewText.chatBetweenMessages,
      ),
      WhatsNewHighlight(
        WhatsNewTopic.conversations,
        title: WhatsNewText.conversationsUnreadTitle,
        text: WhatsNewText.conversationsUnread,
      ),
      WhatsNewHighlight(
        WhatsNewTopic.changes,
        title: WhatsNewText.changesLastTurnTitle,
        text: WhatsNewText.changesLastTurn,
      ),
      WhatsNewHighlight(
        WhatsNewTopic.threadsAgents,
        title: WhatsNewText.threadsAgentsTitle,
        text: WhatsNewText.threadsAgents,
      ),
      WhatsNewHighlight(
        WhatsNewTopic.threadsAgents,
        title: WhatsNewText.threadsRoomsTitle,
        text: WhatsNewText.threadsRooms,
      ),
      WhatsNewHighlight(
        WhatsNewTopic.threadsAgents,
        title: WhatsNewText.threadsProjectsTitle,
        text: WhatsNewText.threadsProjects,
      ),
      WhatsNewHighlight(
        WhatsNewTopic.notifications,
        title: WhatsNewText.notificationsWholeMessageTitle,
        text: WhatsNewText.notificationsWholeMessage,
      ),
      WhatsNewHighlight(
        WhatsNewTopic.look,
        title: WhatsNewText.lookNavigationBarTitle,
        text: WhatsNewText.lookNavigationBar,
      ),
      WhatsNewHighlight(
        WhatsNewTopic.settings,
        title: WhatsNewText.settingsGatewaySshTitle,
        text: WhatsNewText.settingsGatewaySsh,
      ),
    ],
    fixes: [
      WhatsNewText.fixSignInAgain,
      WhatsNewText.fixLongCut,
      WhatsNewText.fixReadingStays,
      WhatsNewText.fixLockScreenPrivacy,
    ],
    credits: [
      WhatsNewCredit(
        author: 'rafael-telles',
        pr: 243,
        issue: 242,
        text: WhatsNewText.creditLinksOutside,
      ),
      WhatsNewCredit(
        author: 'rafael-telles',
        pr: 244,
        text: WhatsNewText.creditSwipeArchive,
      ),
      WhatsNewCredit(
        author: 'rafael-telles',
        pr: 241,
        text: WhatsNewText.creditArchivedDraft,
      ),
      WhatsNewCredit(
        author: 'N-point-N',
        pr: 240,
        issue: 239,
        text: WhatsNewText.creditFalseUnconfirmed,
      ),
      WhatsNewCredit(
        author: 'learn2000',
        pr: 237,
        issue: 236,
        text: WhatsNewText.creditHideStop,
      ),
      WhatsNewCredit(
        author: 'dasunsrule32',
        issue: 233,
        text: WhatsNewText.creditNotificationPreview,
      ),
      WhatsNewCredit(
        author: 'Ilprimo0411',
        issue: 235,
        text: WhatsNewText.creditNavigationBar,
      ),
      WhatsNewCredit(
        author: 'prasad42',
        issue: 238,
        text: WhatsNewText.creditCronRoom,
      ),
    ],
  ),
];

/// La versión más nueva con novedades (la que reabre Acerca de).
WhatsNewRelease get whatsNewLatest => whatsNewReleases.first;

/// versionName sin build (`+14050`) ni sufijo de QA (`-qa`).
String whatsNewVersionKey(String versionName) =>
    versionName.trim().split(RegExp('[-+]')).first;

/// Las novedades de [versionName], si las hay.
WhatsNewRelease? whatsNewForVersion(String versionName) {
  final key = whatsNewVersionKey(versionName);
  for (final release in whatsNewReleases) {
    if (release.version == key) return release;
  }
  return null;
}
