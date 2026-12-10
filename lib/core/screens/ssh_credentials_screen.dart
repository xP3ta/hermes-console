// Editor de credenciales SSH por instancia. Importación fácil: host derivado
// del gateway, clave privada pegada o importada de archivo, passphrase opcional
// o contraseña. "Probar conexión" valida contra el servidor real (con TOFU).
import 'package:hermes_android/core/design/hicons.dart';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../main.dart';
import '../services/connection_manager.dart';
import '../services/ssh_manager.dart';
import '../services/ssh_gateway_connector.dart';
import '../services/ssh_session_kind.dart';
import '../utils/ssh_error.dart';
import '../theme/app_theme.dart';
import '../design/tokens.dart' show HermesSpace;
import '../widgets/hermes_app_bar.dart';
import '../widgets/hermes_ui.dart';
import '../widgets/ssh_host_key_dialog.dart';
import '../widgets/ssh_session_kind_picker.dart';
import '../widgets/secure_screen_scope.dart';
import '../feedback/feedback_policy.dart';

class SshCredentialsScreen extends StatefulWidget {
  final SavedConnection connection;
  const SshCredentialsScreen({required this.connection, super.key});

  @override
  State<SshCredentialsScreen> createState() => _SshCredentialsScreenState();
}

class _SshCredentialsScreenState extends State<SshCredentialsScreen> {
  final _hostCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '22');
  final _userCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _keyCtrl = TextEditingController();
  final _passphraseCtrl = TextEditingController();

  SshAuthMethod _method = SshAuthMethod.key;
  SshSessionKind _sessionKind = SshSessionKind.shell;

  /// The Advanced tile opens by itself once if the saved profile picked
  /// Herdr or tmux (a new key rebuilds it open when the config loads).
  int _advancedLoads = 0;
  bool _hadConfig = false;
  SshConfig? _loadedConfig;
  bool _obscurePass = true;
  bool _saving = false;
  bool _testing = false;
  String? _testOk;
  String? _testError;

  SshManager get _mgr =>
      context.findAncestorStateOfType<HermesAppState>()!.sshManager;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final mgr = _mgr;
    final cfg = await mgr.loadConfig(widget.connection.id);
    if (!mounted) return;
    setState(() {
      _hadConfig = cfg != null;
      _loadedConfig = cfg;
      _hostCtrl.text =
          cfg?.host ?? (mgr.derivedHostFor(widget.connection.id) ?? '');
      _portCtrl.text = '${cfg?.port ?? SshManager.defaultPort}';
      _userCtrl.text = cfg?.username ?? '';
      _method = cfg?.method ?? SshAuthMethod.key;
      _sessionKind = cfg?.sessionKind ?? SshSessionKind.shell;
      _advancedLoads++;
    });
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _userCtrl.dispose();
    _passwordCtrl.dispose();
    _keyCtrl.dispose();
    _passphraseCtrl.dispose();
    super.dispose();
  }

  Future<void> _importKeyFile() async {
    final s = Strings.of(context);
    final res = await FilePicker.platform.pickFiles(withData: true);
    if (res == null || res.files.isEmpty) return;
    final bytes = res.files.first.bytes;
    if (bytes == null) return;
    try {
      final text = utf8.decode(bytes);
      setState(() => _keyCtrl.text = text.trim());
    } catch (e) {
      debugPrint(
        '[ssh-credentials] excepción silenciada (se avisa al usuario y se sigue): ${e.runtimeType}',
      );
      _snack(s.sshcNotText);
    }
  }

  void _snack(String m, [FeedbackKind kind = FeedbackKind.error]) {
    if (mounted) AppFeedback.notify(context, kind, m);
  }

  /// Valida el formulario y devuelve el mensaje de error, o null si OK.
  String? _validate() {
    if (_hostCtrl.text.trim().isEmpty) {
      return Strings.of(context).sshcMissingHost;
    }
    final port = int.tryParse(_portCtrl.text.trim());
    if (port == null || port < 1 || port > 65535) {
      return Strings.of(context).sshcInvalidPort;
    }
    if (_userCtrl.text.trim().isEmpty) {
      return Strings.of(context).sshcMissingUser;
    }
    if (_method == SshAuthMethod.password) {
      if (_passwordCtrl.text.isEmpty && !_hadConfig) {
        return Strings.of(context).sshcWritePassword;
      }
    } else {
      final hasNewKey = _keyCtrl.text.trim().isNotEmpty;
      if (!hasNewKey && !_hadConfig) return Strings.of(context).sshcPasteKey;
      if (hasNewKey) {
        final err = SshManager.validateKey(_keyCtrl.text, _passphraseCtrl.text);
        if (err != null) return localizedSshFailure(Strings.of(context), err);
      }
    }
    return null;
  }

  /// Guarda en Keystore. Si un campo de secreto está vacío y ya había config,
  /// conserva el secreto anterior (pasa null).
  Future<bool> _persist() async {
    final err = _validate();
    if (err != null) {
      _snack(err);
      return false;
    }
    final hasNewKey = _keyCtrl.text.trim().isNotEmpty;
    final hasNewPass = _passwordCtrl.text.isNotEmpty;
    final manager = _mgr;
    Future<void> save() => manager.saveConfig(
      widget.connection.id,
      host: _hostCtrl.text.trim(),
      port: int.parse(_portCtrl.text.trim()),
      username: _userCtrl.text.trim(),
      method: _method,
      sessionKind: _sessionKind,
      password: _method == SshAuthMethod.password && hasNewPass
          ? _passwordCtrl.text
          : null,
      privateKeyPem: _method == SshAuthMethod.key && hasNewKey
          ? _keyCtrl.text.trim()
          : null,
      passphrase: _method == SshAuthMethod.key && hasNewKey
          ? _passphraseCtrl.text
          : null,
    );
    final gateway = SshGatewayConnector.current;
    final changesLogin = hasNewKey || hasNewPass ||
        _loadedConfig?.username != _userCtrl.text.trim() ||
        _loadedConfig?.method != _method;
    if (widget.connection.sshGateway && gateway != null && changesLogin) {
      try {
        await gateway.editCredentials(widget.connection.id, save);
      } catch (error) {
        if (mounted) _snack(localizedSshError(Strings.of(context), error));
        return false;
      }
    } else {
      await save();
    }
    _hadConfig = true;
    return true;
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final ok = await _persist();
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      _snack(Strings.of(context).sshcSaved, FeedbackKind.routine);
      Navigator.pop(context, true);
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testOk = null;
      _testError = null;
    });
    final saved = await _persist();
    if (!saved) {
      if (mounted) setState(() => _testing = false);
      return;
    }
    if (!mounted) return;
    final gateway = SshGatewayConnector.current;
    if (widget.connection.sshGateway && gateway != null) {
      try {
        await gateway.test(
          widget.connection,
          (prompt) async =>
              mounted && await showSshHostKeyDialog(context, prompt),
        );
        if (mounted) {
          setState(() => _testOk = Strings.of(context).statusConnected);
        }
      } catch (error) {
        if (mounted) {
          setState(
            () => _testError = localizedSshGatewayError(
              Strings.of(context),
              error,
            ),
          );
        }
      } finally {
        if (mounted) setState(() => _testing = false);
      }
      return;
    }
    try {
      final client = await _mgr.connect(
        widget.connection.id,
        onHostKey: (p) => showSshHostKeyDialog(context, p),
      );
      await client.authenticated;
      final out = await client.run('echo hermes-ssh-ok && uname -sn');
      client.close();
      if (!mounted) return;
      setState(() {
        _testOk = utf8.decode(out).trim();
        _testing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testError = localizedSshError(Strings.of(context), e);
        _testing = false;
      });
    }
  }

  // H4: FLAG_SECURE mientras esta página está montada.
  @override
  Widget build(BuildContext context) =>
      SecureScreenScope(child: Builder(builder: _buildPage));

  Widget _buildPage(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final isKey = _method == SshAuthMethod.key;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: HermesAppBar(title: Text(Strings.of(context).sshSetupTitle)),
      body: ListView(
        clipBehavior: hermesUnderHeader,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
        children: [
          Text(
            widget.connection.label,
            style: TextStyle(
              fontSize: 13,
              color: colors.secondary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: _field(
                  colors,
                  _hostCtrl,
                  Strings.of(context).i18n131P6Host,
                  hint: Strings.of(context).sshcHostHint,
                  enabled: !widget.connection.sshGateway,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _field(
                  colors,
                  _portCtrl,
                  Strings.of(context).commonPort,
                  enabled: !widget.connection.sshGateway,
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _field(
            colors,
            _userCtrl,
            Strings.of(context).commonUser,
            hint: Strings.of(context).i18n131P6UserExample,
          ),
          const SizedBox(height: 18),
          Text(
            Strings.of(context).sshcAuthMethod,
            style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
          ),
          const SizedBox(height: 8),
          SegmentedButton<SshAuthMethod>(
            segments: [
              ButtonSegment(
                value: SshAuthMethod.key,
                label: Text(Strings.of(context).sshcPrivateKey),
                icon: const Icon(HIcons.vpn_key_outlined, size: 16),
              ),
              ButtonSegment(
                value: SshAuthMethod.password,
                label: Text(Strings.of(context).commonPassword),
                icon: const Icon(HIcons.password_outlined, size: 16),
              ),
            ],
            selected: {_method},
            onSelectionChanged: (s) => setState(() => _method = s.first),
          ),
          const SizedBox(height: 16),
          if (isKey) ..._keyFields(colors) else _passwordField(colors),
          const SizedBox(height: 14),
          _securityNote(colors, isKey),
          const SizedBox(height: 18),
          // Advanced and off by default: the terminal is a plain shell
          // unless the user picks Herdr or tmux here by hand.
          ExpansionTile(
            key: ValueKey('ssh-advanced-$_advancedLoads'),
            initiallyExpanded: _sessionKind != SshSessionKind.shell,
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(bottom: HermesSpace.x1),
            shape: const Border(),
            collapsedShape: const Border(),
            iconColor: colors.textSecondary,
            collapsedIconColor: colors.textDisabled,
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            title: Text(
              Strings.of(context).sAdvanced,
              style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
            ),
            children: [
              SshSessionKindPicker(
                value: _sessionKind,
                onChanged: (kind) => setState(() => _sessionKind = kind),
              ),
            ],
          ),
          if (_testOk != null) ...[
            const SizedBox(height: 14),
            _resultBox(colors, ok: true, text: _testOk!),
          ],
          if (_testError != null) ...[
            const SizedBox(height: 14),
            _resultBox(colors, ok: false, text: _testError!),
          ],
          const SizedBox(height: 22),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _testing || _saving ? null : _test,
                  icon: _testing
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(HIcons.wifi_tethering, size: 16),
                  label: Text(
                    _testing
                        ? Strings.of(context).sshcTesting
                        : Strings.of(context).sshcTest,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _saving || _testing ? null : _save,
                  icon: _saving
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(HIcons.save_outlined, size: 16),
                  label: Text(Strings.of(context).commonSave),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _keyFields(HermesThemeColors colors) {
    return [
      // The same editor also lives in the workspace pane. Keep its label
      // and import action visible when their natural widths do not fit.
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          Text(
            Strings.of(context).sshcPrivateKeyPem,
            style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
          ),
          TextButton.icon(
            onPressed: _importKeyFile,
            icon: const Icon(HIcons.upload_file_outlined, size: 16),
            label: Text(
              Strings.of(context).sshcImportFile,
              style: TextStyle(fontSize: 12),
            ),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ],
      ),
      const SizedBox(height: 6),
      TextField(
        controller: _keyCtrl,
        maxLines: 6,
        minLines: 3,
        autocorrect: false,
        enableSuggestions: false,
        style: TextStyle(
          fontSize: 12,
          fontFamily: 'monospace',
          color: colors.textPrimary,
        ),
        decoration: InputDecoration(
          hintText: _hadConfig
              ? Strings.of(context).i18n131P6StoredKey
              : '-----BEGIN OPENSSH PRIVATE KEY-----',
          hintStyle: TextStyle(fontSize: 11.5, color: colors.textTertiary),
          filled: true,
          fillColor: colors.surfaceVariant.withValues(alpha: 0.4),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
        ),
      ),
      const SizedBox(height: 12),
      _field(
        colors,
        _passphraseCtrl,
        Strings.of(context).sshcPassphrase,
        obscure: true,
        optional: true,
      ),
    ];
  }

  Widget _passwordField(HermesThemeColors colors) {
    return HermesField(
      controller: _passwordCtrl,
      obscure: _obscurePass,
      autocorrect: false,
      enableSuggestions: false,
      label: Strings.of(context).commonPassword,
      hint: _hadConfig ? Strings.of(context).i18n131P6StoredPassword : null,
      suffix: IconButton(
        icon: Icon(
          _obscurePass
              ? HIcons.visibility_outlined
              : HIcons.visibility_off_outlined,
          size: 18,
          color: colors.textSecondary,
        ),
        tooltip: _obscurePass
            ? Strings.of(context).a11yShowSecret
            : Strings.of(context).a11yHideSecret,
        onPressed: () => setState(() => _obscurePass = !_obscurePass),
      ),
    );
  }

  Widget _field(
    HermesThemeColors colors,
    TextEditingController ctrl,
    String label, {
    String? hint,
    bool obscure = false,
    bool optional = false,
    bool enabled = true,
    TextInputType? keyboardType,
  }) {
    return HermesField(
      controller: ctrl,
      enabled: enabled,
      obscure: obscure,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: keyboardType,
      label: label,
      hint: hint,
    );
  }

  Widget _securityNote(HermesThemeColors colors, bool isKey) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceVariant.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(HIcons.shield_outlined, size: 15, color: colors.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              isKey
                  ? Strings.of(context).sshcRecommended
                  : Strings.of(context).sshcPasswordNote,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.45,
                color: colors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _resultBox(
    HermesThemeColors colors, {
    required bool ok,
    required String text,
  }) {
    final tone = ok ? colors.success : colors.error;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tone.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            ok ? HIcons.check_circle_outline : HIcons.error_outline,
            size: 16,
            color: tone,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              ok ? Strings.of(context).sshcConnOk(text) : text,
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                fontFamily: 'monospace',
                color: colors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
