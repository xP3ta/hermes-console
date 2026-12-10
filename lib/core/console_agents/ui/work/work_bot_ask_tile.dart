// «Permisos de los hilos» of a profile, on its page: what the threads its
// bot starts are born with («Todo» by default from plugin 1.2.1). There is
// no «Preguntar antes de empezar un hilo» any more (owner, 29 nov: «ningún
// hilo pide confirmación en la UI»): the app starts every thread a profile
// opens.
// Nothing is shown on a server without Hilos or that cannot say how the
// profile starts threads.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../models/connection.dart';
import '../../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import '../../../widgets/hermes_premium_ui.dart'
    show HermesSegment, HermesSegmentedControl;
import '../../console_agents_client.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_models.dart' show AgentPermissions;
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import 'work_actions.dart';
import 'work_texts.dart';

class WorkAskBeforeStartTile extends StatefulWidget {
  const WorkAskBeforeStartTile({
    required this.connection,
    required this.profile,
    this.hub,
    super.key,
  });

  final SavedConnection connection;
  final String profile;
  final ConsoleAgentsHub? hub;

  @override
  State<WorkAskBeforeStartTile> createState() => _WorkAskBeforeStartTileState();
}

class _WorkAskBeforeStartTileState extends State<WorkAskBeforeStartTile> {
  late final WorkFeed _feed = WorkFeed.acquire(
    widget.connection,
    hub: widget.hub,
  );
  BotWorkStatus? _bot;
  bool _asked = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _feed.addListener(_read);
    _read();
  }

  @override
  void dispose() {
    _feed.removeListener(_read);
    _feed.release();
    super.dispose();
  }

  Future<void> _read() async {
    if (_asked || !_feed.supports(WorkFeature.bots)) return;
    _asked = true;
    try {
      final bots = await _feed.run((client) => client.botsStatus());
      final bot = bots.where((b) => b.profile == widget.profile).firstOrNull;
      if (mounted) setState(() => _bot = bot);
    } on Object {
      // The page shows without it.
    }
  }

  /// «Permisos de los hilos» (c58): what this bot's threads are born with.
  /// «Todo» is the plugin's own default from 1.2.1 and is set without a
  /// warning (owner, 1.5.0); «Preguntar» and «Ediciones» are the owner's
  /// way to give a bot less.
  Future<void> _setPermissions(AgentPermissions value) => _save(
    (client, profile) => client.setBot(profile, threadPermissions: value),
  );

  Future<void> _save(
    Future<BotWorkStatus?> Function(ConsoleAgentsClient client, String profile)
    write,
  ) async {
    final bot = _bot;
    if (bot == null || _saving) return;
    setState(() => _saving = true);
    try {
      final saved = await _feed.run((client) => write(client, bot.profile));
      if (mounted && saved != null) setState(() => _bot = saved);
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bot = _bot;
    if (bot == null) return const SizedBox.shrink();
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    final write = !widget.connection.readOnly && !_saving;
    final permissions = bot.threadPermissions;
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // A plugin before c58 cannot keep it: nothing to show.
          if (permissions != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    s.hilPThreadPermissions,
                    style: HermesType.support.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: HermesSpace.x1),
                  HermesSegmentedControl<AgentPermissions>(
                    key: const ValueKey('work-thread-permissions'),
                    minSegmentHeight: HermesSpace.tap,
                    value: permissions,
                    onChanged: (value) {
                      if (write && value != permissions) {
                        unawaited(_setPermissions(value));
                      }
                    },
                    segments: [
                      for (final value in AgentPermissions.values)
                        HermesSegment(
                          key: ValueKey(
                            'work-thread-permissions-${value.wire}',
                          ),
                          value: value,
                          label: t.permissions(value),
                        ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: HermesSpace.x1),
                    child: Text(
                      t.permissionsHelp(permissions),
                      style: HermesType.support.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
