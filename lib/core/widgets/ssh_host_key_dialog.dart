import 'package:hermes_android/core/design/hicons.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../services/ssh_manager.dart';
import '../theme/app_theme.dart';
import '../design/modal.dart' show showHermesDialogRoute;

/// Diálogo de verificación de host key (TOFU). Se muestra solo cuando el
/// fingerprint es nuevo (primera conexión) o ha cambiado (posible MITM).
/// Devuelve true si el usuario confía en la clave. Con [previousFingerprint]
/// (un equipo de Hilos vuelto a comprobar, §10.27) enseña también la huella
/// que tenía antes, para compararlas.
Future<bool> showSshHostKeyDialog(
  BuildContext context,
  SshHostKeyPrompt prompt, {
  String? previousFingerprint,
}) async {
  final colors = Theme.of(context).hermes;
  final changed = prompt.changed;
  final tone = changed ? colors.error : colors.warning;
  Widget fingerprintBox({
    Key? key,
    required String label,
    required String fingerprint,
    required Color border,
    required Color ink,
  }) => Container(
    key: key,
    width: double.infinity,
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: colors.surfaceVariant,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: border),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 11, color: colors.textTertiary)),
        const SizedBox(height: 4),
        SelectableText(
          fingerprint,
          style: TextStyle(fontSize: 12.5, fontFamily: 'monospace', color: ink),
        ),
      ],
    ),
  );
  final ok = await showHermesDialogRoute<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      // Two fingerprints and large text do not fit a phone unscrolled.
      scrollable: true,
      title: Row(
        children: [
          Icon(
            changed ? HIcons.gpp_bad_outlined : HIcons.verified_user_outlined,
            size: 20,
            color: tone,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              changed
                  ? Strings.of(ctx).sshKeyChangedTitle
                  : Strings.of(ctx).sshNewServerTitle,
              style: TextStyle(fontSize: 16, color: colors.textPrimary),
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            changed
                ? Strings.of(ctx).sshKeyChangedBody
                : Strings.of(ctx).sshNewServerBody,
            style: TextStyle(
              fontSize: 13,
              height: 1.45,
              color: colors.textSecondary,
            ),
          ),
          if (previousFingerprint != null) ...[
            const SizedBox(height: 14),
            fingerprintBox(
              key: const ValueKey('ssh-host-key-previous'),
              label: Strings.of(ctx).hilHostPreviousFingerprint,
              fingerprint: previousFingerprint,
              border: colors.divider,
              ink: colors.textSecondary,
            ),
          ],
          const SizedBox(height: 14),
          fingerprintBox(
            label: Strings.of(ctx).i18n131P6Fingerprint(prompt.type),
            fingerprint: prompt.fingerprint,
            border: tone.withValues(alpha: 0.4),
            ink: colors.textPrimary,
          ),
          const SizedBox(height: 10),
          Text(
            '${Strings.of(ctx).sshCheckCmd}'
            'ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub -E sha256',
            style: TextStyle(
              fontSize: 10.5,
              height: 1.4,
              fontFamily: 'monospace',
              color: colors.textTertiary,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(Strings.of(ctx).commonCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: changed
              ? FilledButton.styleFrom(backgroundColor: colors.error)
              : null,
          child: Text(
            changed
                ? Strings.of(ctx).sshTrustAnyway
                : Strings.of(ctx).sshTrustBtn,
            style: TextStyle(color: colors.onAccent),
          ),
        ),
      ],
    ),
  );
  return ok ?? false;
}
