import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/widgets/chat/composer_hint.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

/// 1462: the placeholder says what send will do; the button keeps its one
/// round shape (T3 ThreadComposer.tsx: stop only with nothing written).
void main() {
  final s = lookupStrings(const Locale('es'));

  String hint({
    bool uploading = false,
    bool attachments = false,
    bool voice = false,
    bool reconnecting = false,
    String? busy,
    String? bot,
  }) => chatComposerHint(
    s,
    uploading: uploading,
    hasAttachments: attachments,
    voiceControls: voice,
    reconnecting: reconnecting,
    busyLabel: busy,
    botName: bot,
    assistantName: 'Hermes',
  );

  test('idle: the assistant hint, or the bot one', () {
    expect(hint(), s.mpnComposerHint('Hermes'));
    expect(hint(bot: 'Ada'), s.botChatComposerHint('Ada'));
  });

  test('busy: what send will do, for each mode', () {
    for (final label in [
      s.q9ComposerQueueHint,
      s.biComposerSteerHint,
      s.biComposerInterruptHint,
    ]) {
      expect(hint(busy: label), label);
    }
  });

  test('uploading and reconnecting keep their word', () {
    expect(
      hint(uploading: true, busy: s.q9ComposerQueueHint),
      s.chaUploadingAttachment,
    );
    expect(hint(reconnecting: true), s.islandReconnecting);
  });

  test('idle with attachments: the instructions hint', () {
    expect(hint(attachments: true), s.chaHintSystem);
  });

  // The owner (Fold 14061): with the agent busy the placeholder, not the button,
  // says what send will do; attachments queue (busyLabel is the queue line).
  test('busy with attachments: what send will do, not the instructions', () {
    expect(
      hint(attachments: true, busy: s.q9ComposerQueueHint),
      s.q9ComposerQueueHint,
    );
  });
}
