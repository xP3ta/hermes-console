// «Añadir equipo» (mock v2 06): a computer the server reaches over SSH
// (§10.8). Its name, its address, user and port, and the key the server
// signs in with: its own, or one already on the server (a path). Importing a
// key is shown and greyed out: `hosts.add` takes only a path on the server
// (plugin `methods.py` `hosts.add`, `hosts.py` `add`: «the key must be an
// absolute path on the server»), so the app never sends a key. «Comprobar y
// añadir» asks the server, which reads the computer's fingerprint; it is
// confirmed after, in its own sheet.
library;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/list.dart' show HermesListGroup, HermesSectionHeader;
import '../../../design/tokens.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/console_loader.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../agents_texts.dart';
import 'work_chrome.dart';
import 'work_form_fields.dart';

/// How the server signs in to the new computer.
enum WorkHostKey { server, path, import }

/// Opens «Añadir equipo»; completes with the computer the server added (its
/// fingerprint still to confirm), or null.
Future<WorkComputer?> showWorkAddHost(BuildContext context, WorkFeed feed) =>
    Navigator.of(context).push<WorkComputer>(
      MaterialPageRoute<WorkComputer>(
        fullscreenDialog: true,
        builder: (_) => WorkAddHostScreen(feed: feed),
      ),
    );

class WorkAddHostScreen extends StatefulWidget {
  const WorkAddHostScreen({required this.feed, super.key});

  final WorkFeed feed;

  @override
  State<WorkAddHostScreen> createState() => _WorkAddHostScreenState();
}

class _WorkAddHostScreenState extends State<WorkAddHostScreen> {
  final TextEditingController _label = TextEditingController();
  final TextEditingController _address = TextEditingController();
  final TextEditingController _user = TextEditingController();
  final TextEditingController _port = TextEditingController(text: '22');
  final TextEditingController _keyPath = TextEditingController();
  WorkHostKey _key = WorkHostKey.server;
  bool _adding = false;
  Object? _error;

  @override
  void dispose() {
    for (final c in [_label, _address, _user, _port, _keyPath]) {
      c.dispose();
    }
    super.dispose();
  }

  int? get _portNumber {
    final number = int.tryParse(_port.text.trim());
    return number != null && number > 0 && number < 65536 ? number : null;
  }

  String get _path => _keyPath.text.trim();

  bool get _ready =>
      !_adding &&
      _label.text.trim().isNotEmpty &&
      _address.text.trim().isNotEmpty &&
      _user.text.trim().isNotEmpty &&
      _portNumber != null &&
      (_key == WorkHostKey.server ||
          (_key == WorkHostKey.path && _path.startsWith('/')));

  Future<void> _add() async {
    if (!_ready) return;
    setState(() {
      _adding = true;
      _error = null;
    });
    try {
      final computer = await widget.feed.run(
        (client) => client.addHost(
          label: _label.text.trim(),
          host: _address.text.trim(),
          user: _user.text.trim(),
          port: _portNumber!,
          key: _key == WorkHostKey.path ? _path : null,
        ),
      );
      if (mounted) Navigator.of(context).pop(computer);
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _adding = false;
          _error = error;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final note = HermesType.support.copyWith(color: colors.textSecondary);
    final error = _error;
    final path = _path;
    void changed(String _) => setState(() {});
    Widget field(
      String name,
      TextEditingController controller,
      String hint, {
      TextInputType type = TextInputType.text,
      IconData? icon,
      String? errorText,
    }) => TextField(
      key: ValueKey('work-add-host-$name'),
      controller: controller,
      enabled: !_adding,
      autocorrect: false,
      keyboardType: type,
      onChanged: changed,
      decoration: workPillDecoration(
        context,
        hint: hint,
        icon: icon,
        errorText: errorText,
      ),
    );

    return WorkSubpage(
      pill: true,
      key: const ValueKey('work-add-host'),
      title: s.hilAddHost,
      bottom: FilledButton(
        key: const ValueKey('work-add-host-save'),
        style: const ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size.fromHeight(HermesSpace.tap)),
        ),
        onPressed: _ready ? _add : null,
        child: _adding
            ? const ConsoleLoader.small()
            : Text(s.hilNewCheckAndAdd),
      ),
      children: [
        field('label', _label, s.hilHostLabel),
        const SizedBox(height: HermesPaneScale.gap),
        field(
          'host',
          _address,
          s.hilNewHostAddressHint,
          type: TextInputType.url,
        ),
        const SizedBox(height: HermesPaneScale.gap),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: field('user', _user, s.hilHostUser)),
            const SizedBox(width: HermesSpace.x3),
            SizedBox(
              width: 96,
              child: field(
                'port',
                _port,
                s.hilHostPort,
                type: TextInputType.number,
                errorText: _port.text.trim().isEmpty || _portNumber != null
                    ? null
                    : '1–65535',
              ),
            ),
          ],
        ),
        HermesSectionHeader(s.hilNewKeyTitle),
        HermesListGroup(
          children: [
            WorkChoiceRow(
              key: const ValueKey('work-add-host-key-server'),
              title: s.hilNewKeyServer,
              subtitle: s.hilNewKeyServerHelp,
              selected: _key == WorkHostKey.server,
              onTap: _adding
                  ? null
                  : () => setState(() => _key = WorkHostKey.server),
            ),
            WorkChoiceRow(
              key: const ValueKey('work-add-host-key-path'),
              title: s.hilNewKeyPath,
              subtitle: s.hilNewKeyPathHelp,
              selected: _key == WorkHostKey.path,
              onTap: _adding
                  ? null
                  : () => setState(() => _key = WorkHostKey.path),
            ),
            // The server takes only a path (`hosts.add`): importing a key
            // is not something the app can do yet.
            WorkChoiceRow(
              key: const ValueKey('work-add-host-key-import'),
              title: s.hilNewKeyImport,
              subtitle: s.hilNewKeyImportHelp,
              selected: false,
              muted: true,
              semanticLabel: '${s.hilNewKeyImport}. ${s.hilNewNeedsServer}',
              trailing: WorkNeedsServerTag(s.hilNewNeedsServer),
            ),
          ],
        ),
        if (_key == WorkHostKey.path) ...[
          const SizedBox(height: HermesPaneScale.gap),
          field(
            'key',
            _keyPath,
            s.hilNewKeyPathField,
            icon: HIcons.folder_outlined,
            errorText: path.isEmpty || path.startsWith('/')
                ? null
                : s.hilTAbsolutePath,
          ),
        ],
        const SizedBox(height: HermesPaneScale.gap),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x1),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.zero,
                child: Icon(
                  HIcons.lock_outline_rounded,
                  size: 16,
                  color: colors.textSecondary,
                ),
              ),
              const SizedBox(width: HermesSpace.x2),
              Expanded(
                child: Text(
                  s.hilNewKeyLockNote,
                  key: const ValueKey('work-add-host-lock-note'),
                  style: note,
                ),
              ),
            ],
          ),
        ),
        if (error != null) ...[
          const SizedBox(height: HermesPaneScale.gap),
          WorkErrorLine(
            key: const ValueKey('work-add-host-error'),
            message: AgentsTexts.of(context).error(error),
          ),
        ],
      ],
    );
  }
}
