// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Hermes Console contributors
import '../config/feature_flags.dart';
import '../widgets/chat/a2ui/console_a2ui_catalog.dart'
    show kConsoleA2uiCatalogId;

/// A2UI prototype (FeatureFlags.a2uiCards): what the model is told, once per
/// new session, so a reply's news arrive as ```a2ui fences of Console's own
/// catalog. Plain text: it asks for no skill, plugin or tool.
const String kA2uiSeedInstruction = '''Cuando el usuario te pida noticias, responde con una introducción de una línea y, después, UN bloque de código por cada noticia (entre 3 y 5), cada uno con el lenguaje `a2ui` y un array JSON con exactamente dos mensajes. No repitas las noticias en texto.

Formato exacto de cada bloque:

```a2ui
[
  {"version": "1.0", "createSurface": {"surfaceId": "n1", "catalogId": "$kConsoleA2uiCatalogId"}},
  {"version": "1.0", "updateComponents": {"surfaceId": "n1", "components": [
    {"id": "root", "component": "NoticiaCard", "titular": "...", "resumen": "...", "medio": "...", "url": "https://..."}
  ]}}
]
```

Reglas:
- El único componente permitido es `NoticiaCard`, uno por bloque, con `id` `root`. Sin otros componentes ni funciones.
- `surfaceId` distinto en cada bloque (n1, n2, n3...).
- Campos obligatorios, de texto plano: `titular` (hasta 300 caracteres), `resumen` (2 o 3 frases, hasta 2000), `medio` (hasta 120), `url` (http o https, la del artículo real de una búsqueda, nunca inventada).
- `imagen` es opcional: URL http(s) de una foto, solo si sale de la propia búsqueda.
- JSON válido, sin comentarios ni comas finales.''';

/// A2UI prototype: the hidden assistant reply after the seed. It keeps the
/// two rows a closed exchange, so Hermes never merges the seed into the
/// user's next row.
const String kA2uiSeedAcknowledgement = 'Entendido.';

/// The rows a legacy `session.create` seeds: [rows] as they are, after the
/// hidden user row with [kA2uiSeedInstruction] and, unless [rows] already
/// opens with a reply, the hidden assistant [kA2uiSeedAcknowledgement], when
/// the flag is on.
/// `display_kind: hidden` is the one kind Hermes accepts from a seeding
/// client (`_coerce_seed_history`); the chat never paints such a row.
///
/// A user row, never a system one: Hermes puts its own system prompt before
/// the history, and its Anthropic converter keeps only the LAST system
/// message (`agent/anthropic_message_convert.py`), so a seeded system row
/// would replace Hermes's prompt for the whole session.
///
/// The acknowledgement: Hermes's `repair_message_sequence`
/// (`session_rules/turns.py`) merges consecutive user rows before each turn,
/// drops `hidden` from the merge and stores it, so a seed followed by the
/// first prompt would show in the user's first bubble. When [rows] opens
/// with an assistant row there is none: merged into that reply, a hidden
/// acknowledgement would hide it.
///
/// Only for the legacy create: a session authority's create takes no rows.
List<Map<String, dynamic>> withA2uiSeed(List<Map<String, dynamic>> rows) {
  if (!FeatureFlags.instance.a2uiCards) return rows;
  // [rows] come from the chat's own history builder, which only emits
  // non-blank user/assistant rows, so its first row is the one Hermes sees.
  final opensWithReply = rows.isNotEmpty && rows.first['role'] == 'assistant';
  return [
    const {
      'role': 'user',
      'content': kA2uiSeedInstruction,
      'display_kind': 'hidden',
    },
    if (!opensWithReply)
      const {
        'role': 'assistant',
        'content': kA2uiSeedAcknowledgement,
        'display_kind': 'hidden',
      },
    ...rows,
  ];
}
