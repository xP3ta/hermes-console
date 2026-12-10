// The explicit Console Agents URL of a connection (plan D6: default = the
// Dashboard host on port 9131, with an explicit field; the default is only
// derived from an http Dashboard that is not loopback, and only used when the
// Bearer may travel there, i.e. Tailscale with the tunnel up). F4a stores it in
// `SavedConnection.agentsUrl`. The instance editor (Avanzado) uses
// [AgentsUrlField.normalize] and [AgentsUrlField.problem] on its own field
// and refuses to save a URL [problem] rejects.
library;

import 'package:flutter/material.dart';

import '../console_agents_endpoint.dart';
import '../console_agents_errors.dart';
import 'agents_texts.dart';

class AgentsUrlField extends StatelessWidget {
  const AgentsUrlField({
    required this.controller,
    this.enabled = true,
    super.key,
  });

  final TextEditingController controller;
  final bool enabled;

  /// What to store: null when empty (derive from the Dashboard host),
  /// otherwise the trimmed text.
  static String? normalize(String text) {
    final value = text.trim();
    return value.isEmpty ? null : value;
  }

  /// Null when [text] is empty or usable; otherwise why not:
  /// - [ConsoleAgentsFailureKind.badEndpoint]: not a URL the client can
  ///   use (no host, another scheme, a query, cleartext to a public address);
  /// - [ConsoleAgentsFailureKind.insecurePath]: a URL the Hermes Bearer would
  ///   never travel to (cleartext to a LAN IP, a `.local` or a bare name), so
  ///   the agents behind it could never be used (1.5.0 fix 2, item 6). TLS,
  ///   loopback and a Tailscale address are kept: the last one carries the
  ///   Bearer while the tunnel is up.
  static ConsoleAgentsFailureKind? problem(String? text) {
    final value = normalize(text ?? '');
    if (value == null) return null;
    final ConsoleAgentsEndpoint endpoint;
    try {
      endpoint = ConsoleAgentsEndpoint.parse(value);
    } on ConsoleAgentsException catch (error) {
      return error.kind;
    }
    return endpoint.carriesCredentials(overlayActive: true)
        ? null
        : ConsoleAgentsFailureKind.insecurePath;
  }

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    return TextFormField(
      key: const ValueKey('agents-url-field'),
      controller: controller,
      enabled: enabled,
      keyboardType: TextInputType.url,
      autocorrect: false,
      enableSuggestions: false,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      decoration: InputDecoration(
        labelText: t.s.acpConnectionUrl,
        helperText: t.s.acpConnectionUrlHint,
        helperMaxLines: 3,
        errorMaxLines: 3,
      ),
      validator: (value) {
        final kind = problem(value);
        return kind == null ? null : t.urlProblem(kind);
      },
    );
  }
}
