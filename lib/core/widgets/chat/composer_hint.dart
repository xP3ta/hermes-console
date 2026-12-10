import '../../../l10n/app_localizations.dart';

/// The chat composer's placeholder: what the field (and send) will do now.
///
/// 1462 (the owner, T3): the send button never changes shape to say it (one flat
/// round button: send, or stop with nothing written while the agent
/// works); the placeholder is where «Poner en cola…», «Guiar al agente…»
/// or «Interrumpir y enviar…» is said. [busyLabel] is that line while the
/// composer holds work, null otherwise.
String chatComposerHint(
  Strings strings, {
  required bool uploading,
  required bool hasAttachments,
  required bool voiceControls,
  required bool reconnecting,
  required String? busyLabel,
  required String? botName,
  required String assistantName,
}) => uploading
    ? strings.chaUploadingAttachment
    // With the agent busy what send will do wins over the instructions
    // hint: attachments queue too (el propietario, Fold 14061).
    : hasAttachments
    ? busyLabel ?? strings.chaHintSystem
    // The voice controls leave a narrow field: a hint that fits it.
    : voiceControls
    ? strings.chaVoiceComposerHint
    // conn-registry C22: past the grace the field says it is reconnecting
    // and stays editable, as Desktop's composer does
    // (use-composer-placeholder.ts `placeholderReconnecting`).
    : reconnecting
    ? strings.islandReconnecting
    : busyLabel ??
          (botName != null
              ? strings.botChatComposerHint(botName)
              : strings.mpnComposerHint(assistantName));
