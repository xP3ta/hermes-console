// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Hermes Console contributors
//
// A2UI prototype (FeatureFlags.a2uiCards, off): a finished reply's ```a2ui
// fence, drawn with Console's own catalog. Whatever is not exactly a surface
// of that catalog whose root is a NoticiaCard (bad JSON, too large, another
// catalog, an unknown component, a message other than createSurface or
// updateComponents, a processing error) shows [A2uiFenceView.fallback]: the
// code block the fence always was.
import 'dart:convert';

import 'package:a2ui_core/a2ui_core.dart';
import 'package:a2ui_flutter/a2ui_flutter.dart';
import 'package:flutter/widgets.dart';

import 'console_a2ui_catalog.dart';

/// Fence language that carries A2UI messages.
const String kA2uiFenceLanguage = 'a2ui';

/// The only messages a fence may hold: no data model, no function calls, no
/// deletes. A fence is one static card.
const ValidationConfig _config = ValidationConfig(
  allowedMessages: ['createSurface', 'updateComponents'],
  maxDepth: 4,
);

/// The messages of [source], or null when it is not a JSON list (or one
/// message) within [kA2uiMaxFenceChars].
List<Object?>? decodeA2uiFence(String source) {
  if (source.length > kA2uiMaxFenceChars) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(source);
  } on FormatException {
    return null;
  }
  return switch (decoded) {
    final List<Object?> list when list.isNotEmpty && list.length <= 8 => list,
    final Map<String, Object?> one => [one],
    _ => null,
  };
}

/// Processes [source] with Console's catalog. The surface, with the
/// processor that owns it, when it is one NoticiaCard and nothing else;
/// otherwise null (the processor already disposed).
({
  MessageProcessor<ComponentImplementation> processor,
  SurfaceModel<ComponentImplementation> surface,
})?
processA2uiFence(String source) {
  final messages = decodeA2uiFence(source);
  if (messages == null) return null;
  final processor = MessageProcessor<ComponentImplementation>(
    catalogs: [consoleA2uiCatalog()],
    validationConfig: _config,
  );
  final created = <SurfaceModel<ComponentImplementation>>[];
  final subscription = processor.model.onSurfaceCreated.subscribe(
    created.add,
  );
  try {
    processor.processMessages(messages);
  } catch (_) {
    // A2uiError, but also a TypeError from a shape no validator expected:
    // the agent's payload never breaks the chat.
    subscription.unsubscribe();
    processor.dispose();
    return null;
  }
  subscription.unsubscribe();
  final surface = created.length == 1 ? created.single : null;
  final ok =
      surface != null &&
      surface.componentsModel.get(surface.rootId)?.type ==
          kNoticiaCardComponent &&
      surface.componentsModel.all.every(
        (c) => c.type == kNoticiaCardComponent,
      );
  if (!ok) {
    processor.dispose();
    return null;
  }
  return (processor: processor, surface: surface);
}

/// A finished ```a2ui fence: the NoticiaCard it describes, or [fallback].
class A2uiFenceView extends StatefulWidget {
  const A2uiFenceView({
    super.key,
    required this.source,
    required this.fallback,
  });

  /// The fence's code, as the agent wrote it.
  final String source;

  /// What the fence shows when it is not a card of Console's catalog.
  final Widget fallback;

  @override
  State<A2uiFenceView> createState() => _A2uiFenceViewState();
}

class _A2uiFenceViewState extends State<A2uiFenceView> {
  MessageProcessor<ComponentImplementation>? _processor;
  SurfaceModel<ComponentImplementation>? _surface;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant A2uiFenceView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) {
      _release();
      _load();
    }
  }

  void _load() {
    final result = processA2uiFence(widget.source);
    _processor = result?.processor;
    _surface = result?.surface;
  }

  void _release() {
    _processor?.dispose();
    _processor = null;
    _surface = null;
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final surface = _surface;
    if (surface == null) return widget.fallback;
    return A2uiSurface(key: ObjectKey(surface), surface: surface);
  }
}
