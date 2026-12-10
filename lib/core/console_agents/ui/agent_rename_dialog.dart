// Renaming an agent session, from the list or from its thread: the app's short
// form dialog.
library;

import 'package:flutter/material.dart';

import '../../design/modal.dart';
import '../../widgets/hermes_premium_ui.dart' show DisposeControllersOnUnmount;
import 'agents_texts.dart';

/// Returns the trimmed new title, or null when cancelled. An empty title
/// cannot be saved.
Future<String?> showAgentRenameDialog(
  BuildContext context, {
  required String current,
}) async {
  final t = AgentsTexts.of(context);
  final field = TextEditingController(text: current);
  final saved = await showHermesFormDialog<bool>(
    context: context,
    title: t.renameSession,
    useRootNavigator: true,
    body: (dialogContext, setState) => DisposeControllersOnUnmount(
      controllers: [field],
      child: TextField(
        key: const ValueKey('agent-rename-field'),
        controller: field,
        autofocus: true,
        maxLength: 200,
        onChanged: (_) => setState(() {}),
      ),
    ),
    enabled: (save) => !save || field.text.trim().isNotEmpty,
    actions: [
      HermesDialogAction(
        label: t.cancel,
        value: false,
        style: HermesDialogActionStyle.cancel,
      ),
      HermesDialogAction(
        key: const ValueKey('agent-rename-save'),
        label: t.save,
        value: true,
      ),
    ],
  );
  if (saved != true) return null;
  final title = field.text.trim();
  return title.isEmpty ? null : title;
}
