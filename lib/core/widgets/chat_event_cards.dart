import 'package:hermes_android/core/design/hicons.dart';
import '../utils/approval_display.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import '../companion/state/companion_controller.dart';
import '../design/modal.dart'
    show HermesDialogAction, HermesDialogActionStyle, showHermesDialog;
import '../models/activity_snapshot.dart';
import '../models/agent_task_list.dart';
import '../models/deferred_tool_call.dart';
import '../models/subagent_activity.dart' show SubagentActivity;
import '../models/tool_label.dart';
import '../models/tool_output.dart';
import '../services/approval_policy.dart';
import '../services/command_risk.dart';
import '../theme/app_theme.dart';
import '../theme/component_profile.dart' show componentMinimumTapTarget;
import '../theme/hermes_tokens.dart' show HermesSpace;
import '../theme/motion.dart' show HermesMotion;
import 'activity_pill.dart' show formatActivityElapsed, formatStepDuration;
import 'activity_sections.dart';
import 'agent_name_scope.dart';
import 'agent_task_widgets.dart';
import 'approval_choice_button.dart';
import 'chat/chat_live_icon.dart';
import 'chat/chat_markdown_body.dart' show kChatCodeFontFamily;
import 'chat/tool_output_cards.dart';
import 'chat/turn_activity_pill.dart';
import 'chat/tool_steps_summary.dart';
import 'chat/live_turn_window.dart';
import 'chat/turn_step_cards.dart';
import 'chat/turn_subagent_card.dart';
import 'chat/turn_thought_row.dart';
import 'chat_turn_activity.dart';
import 'hermes_premium_ui.dart';
import 'interactive_prompt_card.dart' show blockingRequestSurface;
import 'workspace/chat_workspace_host.dart' show ChatWorkspaceTokens;
import '../companion/models/companion_mood.dart';
import 'hermes_pill.dart';
import 'thinking_glyph.dart';
import '../feedback/haptics.dart';

/// Clasificación y renderizado de eventos técnicos del chat.
///
/// PRIORIDAD 2/3 de la fase de corrección crítica: los eventos internos de
/// run/tool/approval NUNCA deben renderizarse como texto bruto (JSON) en el
/// timeline del chat. Aquí se clasifica un mensaje del historial del servidor
/// y se decide si es texto conversacional o un payload interno que debe ir a
/// una tarjeta estructurada (ToolEventCard / ApprovalRequestCard /
/// CommandPreviewCard).

enum ChatEventKind { text, toolEvent, approval }

/// Resultado de clasificar un mensaje del historial.
class ChatEventInfo {
  final ChatEventKind kind;
  String? get command => null;
  String? get description => null;
  String? get output => null;
  int? get exitCode => null;
  final String? status;
  String? get runId => null;
  String? get patternKey => null;
  final bool approvalPending;

  /// Texto a renderizar cuando [kind] == text (markdown normal).
  final String text;

  /// tp1216: herramientas que nombra el propio mensaje (las
  /// `tool_calls[].function.name` de una llamada, o el `tool_name` de un
  /// resultado), con la skill que carga una `skill_view` si su argumento
  /// `name` viene. Vacío cuando el servidor no las nombra.
  final List<({String label, bool skill, String? detail})> tools;

  /// mp1215: the `memory` writes this message describes — from a call's
  /// args, or (for a result) only whether it landed and where.
  final List<MemoryWrite> memory;

  const ChatEventInfo._({
    required this.kind,
    required this.text,
    this.status,
    this.approvalPending = false,
    this.tools = const [],
    this.memory = const [],
  });

  /// lp1215: every logical tool of a `tool_calls` list, with the
  /// deferred-tool bridge (`tool_call`) unwrapped into the tools it invokes.
  static Iterable<({String name, Object? args})> _logicalCalls(
    List calls,
  ) sync* {
    for (final call in calls.take(64)) {
      if (call is! Map) continue;
      final function = call['function'];
      final name = (function is Map ? function['name'] : call['name'])
          ?.toString()
          .trim();
      if (name == null || name.isEmpty) continue;
      final args = function is Map ? function['arguments'] : null;
      final wrapped = unwrapDeferredToolCall(name, args);
      if (wrapped == null) {
        yield (name: name, args: args);
      } else {
        for (final entry in wrapped) {
          yield (name: entry.name, args: entry.arguments);
        }
      }
    }
  }

  static List<MemoryWrite> _callMemory(List calls) => [
    for (final call in _logicalCalls(calls))
      ?MemoryWrite.fromArgs(call.name, call.args),
  ];

  static List<({String label, bool skill, String? detail})> _callTools(
    List calls,
  ) {
    final tools = <({String label, bool skill, String? detail})>[];
    for (final call in _logicalCalls(calls)) {
      final name = call.name;
      if (name.length > 120) continue;
      Object? args = call.args;
      if (args is String && isSkillLoadTool(name)) {
        try {
          args = jsonDecode(args);
        } catch (_) {
          args = null;
        }
      }
      tools.add((
        label: name,
        skill: false,
        detail: isSkillLoadTool(name) ? activityToolDetail(name, args) : null,
      ));
    }
    return List.unmodifiable(tools);
  }

  static const _internalKeys = {
    'command',
    'approval_pending',
    'pattern_key',
    'exit_code',
    'tool_call_id',
  };

  static const _toolRoles = {
    'tool',
    'tool_result',
    'tool_use',
    'function',
    'function_call',
    'tool_call',
  };

  // Los resultados de herramientas pueden contener megabytes de salida. La
  // detección conserva las cinco frases históricas y su semántica sin distinguir
  // mayúsculas, pero evita materializar una copia minúscula de cada payload.
  static final RegExp _approvalMarkerRe = RegExp(
    r'asking the user for approval'
    r'|approval is one-shot'
    r'|pending_approval'
    r'|awaiting_approval'
    r'|waiting_for_approval',
    caseSensitive: false,
  );

  static bool _isApprovalToolResult(String content) =>
      _approvalMarkerRe.hasMatch(content);

  /// Clasifica un mensaje `{role, content, ...}` del historial del servidor.
  ///
  /// Heurística conservadora para no romper respuestas normales del asistente:
  /// solo se trata como payload interno si el content ENTERO parsea como objeto
  /// JSON con al menos una clave interna conocida, o si el rol es de tipo tool.
  factory ChatEventInfo.classify(Map<String, dynamic> msg) {
    final role = (msg['role'] ?? '').toString().toLowerCase();
    final rawContent = msg['content'];
    final textContent = rawContent is String ? rawContent : '';
    if (role != 'user' && role != 'assistant' && !_toolRoles.contains(role)) {
      return const ChatEventInfo._(kind: ChatEventKind.text, text: '');
    }

    // ── Caso 1: el asistente INVOCA una herramienta. ──────────────────────
    // El agente Hermes manda content:"" y la llamada en tool_calls[].function
    // (name + arguments, este último un string JSON con \n escapados). Solo lo
    // tratamos como tarjeta de llamada cuando NO hay prosa: si el assistant
    // mezcla texto + tool_calls, mostramos el texto (el resultado llegará luego
    // como mensaje role=tool).
    final toolCalls = msg['tool_calls'];
    if (toolCalls is List &&
        toolCalls.isNotEmpty &&
        textContent.trim().isEmpty) {
      return ChatEventInfo._(
        kind: ChatEventKind.toolEvent,
        text: '',
        status: 'llamada',
        tools: _callTools(toolCalls),
        memory: List.unmodifiable(_callMemory(toolCalls)),
      );
    }

    // ── Caso 2: resultado de una herramienta (role=tool/...). ─────────────
    // El content puede ser JSON puro, JSON + "\n\n[Tool loop warning: …]" o
    // texto plano. La señal de aprobación viene EMBEBIDA en el string de error.
    if (_toolRoles.contains(role)) {
      final isApproval = _isApprovalToolResult(textContent);

      if (isApproval) {
        return const ChatEventInfo._(
          kind: ChatEventKind.approval,
          text: '',
          status: 'pending_approval',
          approvalPending: true,
        );
      }
      final resultName = (msg['tool_name'] ?? msg['name'])?.toString().trim();
      final memoryResult = isMemoryTool(resultName ?? '')
          ? MemoryWrite.settle(null, textContent)
          : null;
      return ChatEventInfo._(
        kind: ChatEventKind.toolEvent,
        text: '',
        status: 'completado',
        memory: memoryResult == null ? const [] : [memoryResult],
        tools:
            resultName == null || resultName.isEmpty || resultName.length > 120
            ? const []
            : [(label: resultName, skill: false, detail: null)],
      );
    }

    // ── Caso 3: payload JSON con claves internas (compat. formato antiguo). ─
    Map<String, dynamic>? payload;
    if (rawContent is Map<String, dynamic>) {
      payload = rawContent;
    } else if (rawContent is String) {
      payload = _tryParseLeadingJson(rawContent);
    }

    final hasInternal =
        payload != null && payload.keys.any(_internalKeys.contains);

    if (payload == null || !hasInternal) {
      // Mensaje conversacional normal (incluye bloques de código markdown).
      return ChatEventInfo._(kind: ChatEventKind.text, text: textContent);
    }

    final status = (payload['status'] ?? msg['status'])?.toString();

    final approvalPending =
        payload['approval_pending'] == true ||
        status == 'pending_approval' ||
        status == 'awaiting_approval' ||
        status == 'waiting_for_approval';

    final kind = approvalPending
        ? ChatEventKind.approval
        : ChatEventKind.toolEvent;

    return ChatEventInfo._(
      kind: kind,
      text: '',
      status: approvalPending ? 'pending_approval' : 'completado',
      approvalPending: approvalPending,
    );
  }

  /// Parsea el PRIMER objeto JSON balanceado al inicio de [s], tolerando texto
  /// extra después (p.ej. `{...}\n\n[Tool loop warning: …]`). Devuelve null si
  /// no empieza por un objeto JSON válido.
  static Map<String, dynamic>? _tryParseLeadingJson(String s) {
    final t = s.trimLeft();
    if (!t.startsWith('{')) return null;
    int depth = 0;
    bool inStr = false;
    bool esc = false;
    for (int i = 0; i < t.length; i++) {
      final c = t[i];
      if (inStr) {
        if (esc) {
          esc = false;
        } else if (c == '\\') {
          esc = true;
        } else if (c == '"') {
          inStr = false;
        }
      } else if (c == '"') {
        inStr = true;
      } else if (c == '{') {
        depth++;
      } else if (c == '}') {
        depth--;
        if (depth == 0) {
          try {
            final d = jsonDecode(t.substring(0, i + 1));
            return d is Map<String, dynamic> ? d : null;
          } catch (error) {
            debugPrint(
              '[chat-cards] malformed legacy tool envelope '
              '(${error.runtimeType})',
            );
            return null;
          }
        }
      }
    }
    return null;
  }
}

/// Color asociado al nivel de riesgo de un comando.
Color commandRiskColor(CommandRisk risk, HermesThemeColors colors) =>
    switch (risk) {
      CommandRisk.low => colors.success,
      CommandRisk.medium => colors.warning,
      CommandRisk.high => colors.error,
    };

// ─────────────────────────────────────────────────────────────────────────────
// CommandPreviewCard — comando en monoespaciado, colapsado si es largo, copiar
// ─────────────────────────────────────────────────────────────────────────────

class CommandPreviewCard extends StatefulWidget {
  final String command;

  /// Umbral para colapsar por defecto (caracteres o saltos de línea).
  final int collapseThreshold;

  const CommandPreviewCard({
    required this.command,
    this.collapseThreshold = 160,
    super.key,
  });

  @override
  State<CommandPreviewCard> createState() => _CommandPreviewCardState();
}

class _CommandPreviewCardState extends State<CommandPreviewCard> {
  bool _expanded = false;
  bool _copied = false;

  bool get _isLong =>
      widget.command.length > widget.collapseThreshold ||
      '\n'.allMatches(widget.command).length > 2;

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.command));
    HermesHaptics.selection();
    setState(() => _copied = true);
    Future.delayed(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    final risk = assessCommandRisk(widget.command);
    final riskColor = commandRiskColor(risk, colors);
    final collapsed = _isLong && !_expanded;
    final display = collapsed
        ? '${widget.command.substring(0, widget.collapseThreshold).trimRight()}…'
        : widget.command;

    return Container(
      decoration: BoxDecoration(
        color: colors.background.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: riskColor.withValues(alpha: 0.30)),
      ),
      padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(HIcons.terminal, size: 13, color: riskColor),
              const SizedBox(width: 6),
              HermesPill(color: riskColor, label: risk.label, showDot: false),
              const Spacer(),
              _IconAction(
                icon: _copied ? HIcons.check : HIcons.content_copy,
                color: _copied ? colors.accent : colors.textSecondary,
                tooltip: s.cevCopyTooltip,
                onTap: _copy,
              ),
            ],
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            // Text (no SelectableText): SelectableText registra un
            // SelectionRegistrarScope que al desmontarse durante el streaming /
            // transiciones revienta con "_dependents.isEmpty". Mismo motivo por
            // el que el chat usa MarkdownBody con selectable:false.
            child: Text(
              display,
              style: TextStyle(
                // Monoespaciado: un comando se lee como en una terminal.
                fontFamily: 'monospace',
                fontSize: 12.5,
                height: 1.4,
                color: colors.textPrimary,
              ),
            ),
          ),
          if (_isLong) ...[
            const SizedBox(height: 4),
            GestureDetector(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Text(
                _expanded ? s.cevHide : s.cevShowFull,
                style: TextStyle(fontSize: 11, color: colors.accent),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ToolEventCard — salida de herramienta colapsada (P3: no JSON bruto)
// ─────────────────────────────────────────────────────────────────────────────

class ToolEventCard extends StatefulWidget {
  final ChatEventInfo info;

  const ToolEventCard({required this.info, super.key});

  @override
  State<ToolEventCard> createState() => _ToolEventCardState();
}

class _ToolEventCardState extends State<ToolEventCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    final info = widget.info;
    final exit = info.exitCode;
    final ok = exit == null || exit == 0;
    final stateColor = ok ? colors.success : colors.error;
    final isCall = info.status == 'llamada';
    final summary = exit != null
        ? (ok ? s.cevExitOk : s.cevExitFailed(exit))
        : (info.status ?? s.cevStatusDone);
    // Nombre de la herramienta (write_file, execute_code…) si el servidor lo da.
    final toolLabel = (info.description != null && info.description!.isNotEmpty)
        ? info.description!
        : s.cevToolFallback;

    return Padding(
      padding: const EdgeInsets.only(left: 12, right: 40, top: 4, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _expanded = !_expanded),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: [
                  Icon(
                    isCall
                        ? HIcons.arrow_outward_rounded
                        : HIcons.build_circle_outlined,
                    size: 15,
                    color: stateColor,
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      toolLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    summary,
                    style: TextStyle(
                      color: stateColor,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: Icon(
                      HIcons.expand_more,
                      size: 16,
                      color: colors.textDisabled,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            child: _expanded
                ? Padding(
                    padding: const EdgeInsets.only(top: 9),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (info.command != null)
                          CommandPreviewCard(command: info.command!),
                        if (info.output != null) ...[
                          const SizedBox(height: 8),
                          _OutputBlock(output: info.output!),
                        ],
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

class _OutputBlock extends StatelessWidget {
  final String output;
  const _OutputBlock({required this.output});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final trimmed = output.length > 2000
        ? Strings.of(
            context,
          ).i18n131P6TruncatedOutput(output.substring(0, 2000))
        : output;
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxHeight: 220),
      decoration: BoxDecoration(
        color: colors.background.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.divider.withValues(alpha: 0.55)),
      ),
      padding: const EdgeInsets.all(10),
      child: SingleChildScrollView(
        // Text, no SelectableText: evita el crash _dependents.isEmpty al
        // desmontar el SelectionRegistrarScope durante streaming/transiciones.
        child: Text(
          trimmed,
          style: TextStyle(
            // Monoespaciado: la salida de herramienta/logs mantiene columnas.
            fontFamily: 'monospace',
            fontSize: 12,
            height: 1.4,
            color: colors.textSecondary,
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ToolActivityGroup — TODA la actividad de un turno (llamadas, resultados,
// aprobaciones) en UN solo desplegable colapsado. Sustituye a la pila de
// tarjetas sueltas: el chat queda limpio y el detalle vive bajo demanda.
// ─────────────────────────────────────────────────────────────────────────────

class ToolActivityGroup extends StatefulWidget {
  final List<ChatEventInfo> events;

  const ToolActivityGroup({required this.events, super.key});

  @override
  State<ToolActivityGroup> createState() => _ToolActivityGroupState();
}

class _ToolActivityGroupState extends State<ToolActivityGroup> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final events = widget.events;
    final n = events.length;
    final hasApproval = events.any((e) => e.kind == ChatEventKind.approval);
    final anyFailed = events.any((e) => e.exitCode != null && e.exitCode != 0);
    // Un fallo acompañado de algún paso correcto = recuperado → ámbar, no rojo.
    // Rojo solo si todo lo ejecutado falló (error real, no ruido interno).
    final anyOk = events.any((e) => e.exitCode == 0);
    final accent = hasApproval
        ? colors.warning
        : (anyFailed
              ? (anyOk ? colors.warning : colors.error)
              : colors.textSecondary);

    // tp1216: qué usó la tanda. Cuentan las llamadas; los resultados solo
    // si ninguna llamada nombra herramientas (así una llamada y su
    // resultado no suman dos).
    final calls = [
      for (final e in events)
        if (e.status == 'llamada') ...e.tools,
    ];
    final source = calls.isNotEmpty
        ? calls
        : [for (final e in events) ...e.tools];
    final tools = summarizeToolRun(
      source.map(
        (t) =>
            (label: t.label, skill: t.skill, detail: t.detail, running: false),
      ),
    );

    // mp1215: each memory result settles the oldest unmatched memory call
    // (args give action/target/preview); only confirmed writes are marked.
    final pendingMemoryCalls = <MemoryWrite>[];
    final landedMemory = <MemoryWrite>[];
    for (final e in events) {
      if (e.status == 'llamada') {
        pendingMemoryCalls.addAll(e.memory);
        continue;
      }
      for (final result in e.memory) {
        final call = pendingMemoryCalls.isEmpty
            ? null
            : pendingMemoryCalls.removeAt(0);
        if (!result.landed) continue;
        landedMemory.add(
          MemoryWrite(
            action: call?.action ?? result.action,
            userTarget: result.userTarget || (call?.userTarget ?? false),
            landed: true,
            preview: call?.preview,
          ),
        );
      }
    }

    // Subtítulo colapsado: el resumen, o "actividad" sin nombres/al expandir.
    final s = Strings.of(context);
    final headLabel = s.cevActivity;

    return Padding(
      padding: const EdgeInsets.only(left: 12, right: 40, top: 2, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Línea fina, sin tarjeta: casi un separador. El detalle vive bajo
          // demanda al expandir.
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 2),
              child: Row(
                children: [
                  Icon(HIcons.bolt_rounded, size: 14, color: accent),
                  const SizedBox(width: 7),
                  Flexible(
                    // ct1215: the same words as a turn's folded line, so an
                    // old chat reads like a new one.
                    child: tools.isNotEmpty && !_expanded
                        ? Text(
                            toolRunSummaryParts(s, tools).join(' · '),
                            key: const ValueKey('tool-run-summary'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.textSecondary,
                            ),
                          )
                        : Text(
                            headLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.textTertiary,
                            ),
                          ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    s.cevStepCount(n),
                    style: TextStyle(
                      fontSize: 10.5,
                      color: colors.textTertiary,
                    ),
                  ),
                  if (hasApproval) ...[
                    const SizedBox(width: 7),
                    Icon(
                      HIcons.lock_outline_rounded,
                      size: 12,
                      color: colors.warning,
                    ),
                  ],
                  const SizedBox(width: 6),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: Icon(
                      HIcons.expand_more,
                      size: 15,
                      color: colors.textDisabled,
                    ),
                  ),
                ],
              ),
            ),
          ),
          memorySavedMarkers(
            landedMemory,
            padding: const EdgeInsets.only(left: 2),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            child: _expanded
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(8, 3, 0, 2),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [for (final e in events) _ToolStep(info: e)],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

/// Un paso dentro de [ToolActivityGroup]: nombre de la herramienta + estado y,
/// bajo demanda, el comando/código y la salida. Compacto y sin SelectableText.
class _ToolStep extends StatefulWidget {
  final ChatEventInfo info;
  const _ToolStep({required this.info});

  @override
  State<_ToolStep> createState() => _ToolStepState();
}

class _ToolStepState extends State<_ToolStep> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    final info = widget.info;
    final isApproval = info.kind == ChatEventKind.approval;
    final exit = info.exitCode;
    final failed = exit != null && exit != 0;
    // A step that went well keeps the timeline's one quiet ink; only a
    // failure (and an approval, which needs the reader) takes a colour.
    final color = isApproval
        ? colors.warning
        : (failed ? colors.error : colors.textSecondary);

    final String label;
    if (isApproval) {
      label = s.cevStatusApproval;
    } else if (info.status == 'llamada') {
      label = s.cevStatusCall;
    } else if (exit != null) {
      label = failed ? 'exit $exit' : 'ok';
    } else {
      label = s.cevStatusDone;
    }

    // ct1215: each tool in the words every other surface uses, never its
    // id; Hermes' own bridge tools are not named at all.
    final named = {
      for (final tool in info.tools)
        if (!isInternalActivityLabel(tool.label))
          [
            toolOrSkillStepTitle(
              s,
              tool.label,
              running: false,
              detail: tool.detail,
            ),
            ?tool.detail,
          ].join(' · '),
    };
    final name = (info.description != null && info.description!.isNotEmpty)
        ? info.description!
        : (named.isNotEmpty ? named.join(', ') : s.cevToolFallback);
    final hasDetail =
        (info.command != null && info.command!.isNotEmpty) ||
        (info.output != null && info.output!.isNotEmpty);

    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: hasDetail ? () => setState(() => _open = !_open) : null,
            child: Row(
              children: [
                Icon(
                  isApproval
                      ? HIcons.verified_user_outlined
                      : (info.status == 'llamada'
                            ? HIcons.arrow_outward_rounded
                            : HIcons.check_circle_outline),
                  size: 13,
                  color: color,
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: colors.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 7),
                HermesPill(color: color, label: label, showDot: false),
                if (hasDetail) ...[
                  const Spacer(),
                  AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: const Duration(milliseconds: 150),
                    child: Icon(
                      HIcons.expand_more,
                      size: 14,
                      color: colors.textDisabled,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (_open && hasDetail) ...[
            const SizedBox(height: 6),
            if (info.command != null && info.command!.isNotEmpty)
              CommandPreviewCard(command: info.command!),
            if (info.output != null && info.output!.isNotEmpty) ...[
              const SizedBox(height: 6),
              _OutputBlock(output: info.output!),
            ],
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ApprovalCommandBox — el comando/código que pide permiso, en monoespaciado y
// con botón de copiar. Compartido por la tarjeta inline del chat y la de runs
// para que el usuario SIEMPRE pueda copiar el comando exacto en formato código.
// ─────────────────────────────────────────────────────────────────────────────

class ApprovalCommandBox extends StatefulWidget {
  final String command;

  /// Comando corto de una sola línea ⇒ scroll horizontal; multilínea ⇒ vertical.
  final bool oneLine;

  const ApprovalCommandBox({
    required this.command,
    required this.oneLine,
    super.key,
  });

  @override
  State<ApprovalCommandBox> createState() => _ApprovalCommandBoxState();
}

class _ApprovalCommandBoxState extends State<ApprovalCommandBox> {
  bool _copied = false;

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.command));
    HermesHaptics.selection();
    setState(() => _copied = true);
    Future.delayed(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colors.background.withValues(alpha: 0.5),
        // TODO(token): HermesRadius.row once Ola 2 lands.
        borderRadius: BorderRadius.circular(ChatWorkspaceTokens.rowRadius),
        border: Border.all(color: colors.divider.withValues(alpha: 0.55)),
      ),
      padding: const EdgeInsets.fromLTRB(11, 0, 0, 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Cabecera mínima: icono de terminal + copiar (a la derecha), con
          // su zona táctil de 48 dp y el glifo pequeño (AUDITORIA T8).
          Row(
            children: [
              Icon(HIcons.terminal, size: 12, color: colors.textSecondary),
              const Spacer(),
              IconButton(
                key: const ValueKey('approval-copy-command'),
                onPressed: _copy,
                tooltip: s.cevCopyTooltip,
                iconSize: 14,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: componentMinimumTapTarget,
                  height: componentMinimumTapTarget,
                ),
                color: _copied ? colors.accent : colors.textSecondary,
                icon: Icon(_copied ? HIcons.check : HIcons.content_copy),
              ),
            ],
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 132),
            child: SingleChildScrollView(
              scrollDirection: widget.oneLine ? Axis.horizontal : Axis.vertical,
              child: Text(
                widget.command,
                maxLines: widget.oneLine ? 1 : null,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.4,
                  fontFamily: kChatCodeFontFamily,
                  color: colors.textPrimary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ChatApprovalCard — aprobación inline en el chat (socket de Desktop). Tarjeta
// limpia con el código a ejecutar y los 4 botones: permitir / denegar /
// esta sesión / siempre. Pensada para vivir encima de la barra de entrada.
// ─────────────────────────────────────────────────────────────────────────────

class ChatApprovalCard extends StatelessWidget {
  final Map<String, dynamic> approval;
  final bool busy;
  final void Function(String choice) onChoice;

  /// Mascota (companion) para el toque sutil del encabezado: tu asistente
  /// "esperando" tu decisión. Si es null o está apagada, cae a un icono.
  final CompanionController? companion;

  const ChatApprovalCard({
    required this.approval,
    required this.busy,
    required this.onChoice,
    this.companion,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    final agentName = AgentNameScope.of(context);
    final command = (approval['command'] ?? approval['code'] ?? '')
        .toString()
        .trim();
    final description = (approval['description'] ?? approval['tool'] ?? '')
        .toString()
        .trim();
    final risk = assessCommandRisk(command.isEmpty ? description : command);
    final riskColor = commandRiskColor(risk, colors);
    // Qué mostrar como "lo que se va a ejecutar": preferimos el comando/código;
    // si no hay, una etiqueta corta de la herramienta (nunca el volcado técnico
    // en inglés del servidor).
    final what = command.isNotEmpty ? command : description;
    final oneLine = !what.contains('\n') && what.length <= 80;
    final allowed = permittedApprovalChoices(approval);
    // What «Siempre» will allow, as Desktop names it (request.description).
    final alwaysPattern = description.isNotEmpty
        ? description
        : (approval['pattern_key'] ?? what).toString();

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: DecoratedBox(
        key: const ValueKey('approval-card-surface'),
        // v25 `.apv`: the accent's tint, radius 22, like the clarify card.
        decoration: BoxDecoration(
          color: blockingRequestSurface(colors),
          // TODO(token): HermesRadius.card once Ola 2 lands.
          borderRadius: BorderRadius.circular(ChatWorkspaceTokens.cardRadius),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
          child: Semantics(
            container: true,
            label: s.mpnPermissionHeadline(agentName),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(
                      HIcons.shield_outlined,
                      size: 20,
                      color: colors.textSecondary,
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            s.mpnPermissionHeadline(agentName),
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: colors.textPrimary,
                            ),
                          ),
                          if (description.isNotEmpty &&
                              description != what) ...[
                            const SizedBox(height: 2),
                            Text(
                              description,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: colors.textSecondary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (busy)
                      // The answer is on its way (Desktop's spinner on the
                      // pressed button): said once, not repeated.
                      Semantics(
                        key: const ValueKey('approval-responding'),
                        label: s.chaStatusWaiting,
                        liveRegion: true,
                        child: SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: colors.accent,
                          ),
                        ),
                      )
                    else
                      Text(
                        risk.label,
                        style: TextStyle(
                          color: riskColor,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
                if (what.isNotEmpty) ...[
                  const SizedBox(height: 11),
                  ApprovalCommandBox(command: what, oneLine: oneLine),
                ],
                const SizedBox(height: 13),
                if (allowed.contains('once') || allowed.contains('deny'))
                  Row(
                    children: [
                      if (allowed.contains('once'))
                        Expanded(
                          child: Tooltip(
                            message: s.apx1215ScopeOnceHint,
                            child: ApprovalChoiceButton(
                              key: const ValueKey('approval-allow'),
                              label: s.cevAllow,
                              icon: HIcons.check_rounded,
                              // v25: «Permitir» is the primary action.
                              color: colors.accent,
                              onColor: colors.onAccent,
                              filled: true,
                              busy: busy,
                              onTap: () => onChoice('once'),
                            ),
                          ),
                        ),
                      if (allowed.contains('once') && allowed.contains('deny'))
                        const SizedBox(width: 9),
                      if (allowed.contains('deny'))
                        Expanded(
                          child: ApprovalChoiceButton(
                            key: const ValueKey('approval-deny'),
                            label: s.cevDeny,
                            icon: HIcons.close_rounded,
                            // v25: «Denegar» neutral, not red.
                            color: colors.textPrimary,
                            busy: busy,
                            onTap: () => onChoice('deny'),
                          ),
                        ),
                    ],
                  ),
                if (allowed.contains('session') || allowed.contains('always'))
                  const SizedBox(height: 10),
                if (allowed.contains('session') || allowed.contains('always'))
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 4,
                    runSpacing: 2,
                    children: [
                      Text(
                        '${s.cevRemember}:',
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.textTertiary,
                        ),
                      ),
                      if (allowed.contains('session'))
                        Tooltip(
                          message: s.apx1215ScopeSessionHint,
                          child: _ScopeChip(
                            label: s.cevThisSession,
                            icon: HIcons.repeat_rounded,
                            busy: busy,
                            semanticHint: s.cevRemember,
                            onTap: () => onChoice('session'),
                          ),
                        ),
                      if (allowed.contains('always'))
                        Tooltip(
                          message: s.apx1215ScopeAlwaysHint,
                          child: _ScopeChip(
                            key: const ValueKey('approval-always'),
                            label: s.cevAlways,
                            icon: HIcons.all_inclusive_rounded,
                            busy: busy,
                            semanticHint: s.cevRemember,
                            onTap: () => unawaited(
                              _confirmAlways(
                                context,
                                command: command,
                                pattern: alwaysPattern,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// «Siempre» is permanent: Desktop asks first (`tool/approval.tsx:390-416`,
  /// `alwaysTitle` / `alwaysDescription(request.description)` with the
  /// command), and only then answers `always`.
  Future<void> _confirmAlways(
    BuildContext context, {
    required String command,
    required String pattern,
  }) async {
    final s = Strings.of(context);
    final confirmed = await showHermesDialog<bool>(
      context: context,
      surfaceKey: const ValueKey('approval-always-dialog'),
      title: s.approvalAlwaysTitle,
      message: [
        s.approvalAlwaysBody(pattern),
        if (command.isNotEmpty) command,
      ].join('\n\n'),
      actions: [
        HermesDialogAction(
          key: const ValueKey('approval-always-cancel'),
          label: s.commonCancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          key: const ValueKey('approval-always-confirm'),
          label: s.approvalAlwaysConfirm,
          value: true,
          style: HermesDialogActionStyle.destructive,
        ),
      ],
    );
    if (confirmed == true && !busy) onChoice('always');
  }
}

/// Acciones secundarias para ampliar el alcance de la aprobación.
class _ScopeChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool busy;
  final String semanticHint;
  final VoidCallback onTap;

  const _ScopeChip({
    super.key,
    required this.label,
    required this.icon,
    required this.busy,
    required this.semanticHint,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final onPressed = busy ? null : onTap;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: label,
      hint: semanticHint,
      onTap: onPressed,
      child: ExcludeSemantics(
        child: TextButton.icon(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            foregroundColor: colors.textSecondary,
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            textStyle: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
            shape: const StadiumBorder(),
            overlayColor: colors.textSecondary.withValues(alpha: 0.12),
          ),
          icon: Icon(icon, size: 13),
          label: Text(label),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ApprovalRequestCard — aprobación pendiente con resolución inline
// ─────────────────────────────────────────────────────────────────────────────
//
// Tarjeta de aprobación del chat: muestra el estado de la aprobación. La
// aprobación se resuelve por el socket de Desktop (ChatApprovalCard); aquí solo
// se ofrece abrir el registro antiguo en Tareas. Nunca se renderiza el JSON
// crudo ni se finge un approve/deny que el backend no soporta.

class ApprovalRequestCard extends StatefulWidget {
  final ChatEventInfo info;

  /// Abrir el run asociado en Ejecuciones (si hay runId y sigue pendiente).
  final void Function(String runId)? onOpenInRuns;

  const ApprovalRequestCard({required this.info, this.onOpenInRuns, super.key});

  @override
  State<ApprovalRequestCard> createState() => _ApprovalRequestCardState();
}

class _ApprovalRequestCardState extends State<ApprovalRequestCard> {
  bool get _pending => widget.info.approvalPending;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final info = widget.info;

    // Color de acento según el estado del servidor.
    final accent = _pending ? colors.warning : colors.textSecondary;

    final s = Strings.of(context);
    final String title;
    final String pillLabel;
    if (_pending) {
      title = s.cevApprovalRequired;
      pillLabel = s.cevApprovalPending;
    } else {
      title = s.cevApprovalHistorical;
      pillLabel = info.status ?? s.cevApprovalDefaultStatus;
    }

    return Padding(
      padding: const EdgeInsets.only(left: 12, right: 40, top: 6, bottom: 4),
      child: Semantics(
        container: true,
        label: title,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(HIcons.verified_user_outlined, size: 16, color: accent),
                const SizedBox(width: 7),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
                const Spacer(),
                Text(
                  pillLabel,
                  style: TextStyle(
                    color: accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            if (info.description != null) ...[
              const SizedBox(height: 7),
              Text(
                info.description!,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.4,
                  color: colors.textSecondary,
                ),
              ),
            ],
            if (info.command != null) ...[
              const SizedBox(height: 9),
              CommandPreviewCard(command: info.command!),
            ],
            if (info.patternKey != null) ...[
              const SizedBox(height: 6),
              Text(
                s.cevPatternKey(info.patternKey!),
                style: TextStyle(fontSize: 10.5, color: colors.textTertiary),
              ),
            ],
            const SizedBox(height: 10),
            _buildAction(colors, accent),
          ],
        ),
      ),
    );
  }

  Widget _buildAction(HermesThemeColors colors, Color accent) {
    final info = widget.info;
    final s = Strings.of(context);

    // Pendiente con runId: abrir el registro en Tareas.
    if (_pending && info.runId != null && widget.onOpenInRuns != null) {
      return TextButton.icon(
        onPressed: () => widget.onOpenInRuns!(info.runId!),
        style: TextButton.styleFrom(foregroundColor: accent),
        icon: const Icon(HIcons.open_in_new, size: 14),
        label: Text(s.cevOpenInRuns, style: const TextStyle(fontSize: 12)),
      );
    }

    // Nada accionable: nota informativa.
    return Text(
      _pending ? s.cevResolveInRuns : s.cevResolvedRecord,
      style: TextStyle(
        fontSize: 11,
        fontStyle: FontStyle.italic,
        color: colors.textTertiary,
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// tp1216 · Resumen de una tanda de herramientas en UNA línea
// ─────────────────────────────────────────────────────────────────────────────

/// Una entrada del resumen: una herramienta con sus llamadas o una skill por
/// su nombre, en el orden en que apareció por primera vez.
final class ToolRunSummaryItem {
  const ToolRunSummaryItem({
    required this.label,
    required this.count,
    required this.skill,
    required this.running,
    this.memory = false,
  });

  final String label;
  final int count;

  /// mp1215: the agent's `memory` tool, named on its own («memoria»).
  final bool memory;

  /// Es una skill: o el gateway marcó el paso como `skill`, o es una carga
  /// `skill_view` cuyo argumento `name` la identifica.
  final bool skill;

  /// Alguna de sus llamadas sigue en curso.
  final bool running;
}

/// Agrega los pasos de una tanda por herramienta/skill. Solo usa lo que el
/// servidor dio (nombre del paso, su tipo y el detalle seguro ya proyectado);
/// una `skill_view` sin nombre conocido cuenta como herramienta normal.
/// Las skills van primero: son lo más informativo de la tanda.
List<ToolRunSummaryItem> summarizeToolRun(
  Iterable<({String label, bool skill, String? detail, bool running})> steps,
) {
  final order = <String>[];
  final counts = <String, int>{};
  final running = <String>{};
  final skills = <String>{};
  for (final step in steps) {
    final label = step.label.trim();
    if (label.isEmpty || isInternalActivityLabel(label)) continue;
    String name = label;
    var skill = step.skill;
    if (!skill && isMemoryTool(label)) {
      final key = 'm:memory';
      if (!counts.containsKey(key)) order.add(key);
      counts[key] = (counts[key] ?? 0) + 1;
      if (step.running) running.add(key);
      continue;
    }
    if (!skill && isSkillLoadTool(label)) {
      final detail = step.detail?.trim();
      if (detail != null && detail.isNotEmpty) {
        name = detail.split(' → ').first.trim();
        skill = name.isNotEmpty;
        if (!skill) name = label;
      }
    }
    // QA 9489: a skill loaded as `hyperframes` and as
    // `creative/hyperframes` is one skill; the category prefix is dropped.
    if (skill) {
      final bare = name.split('/').last.trim();
      if (bare.isNotEmpty) name = bare;
    }
    final key = '${skill ? 's' : 't'}:$name';
    if (!counts.containsKey(key)) order.add(key);
    counts[key] = (counts[key] ?? 0) + 1;
    if (skill) skills.add(key);
    if (step.running) running.add(key);
  }
  final items = [
    for (final key in order)
      ToolRunSummaryItem(
        label: key.substring(2),
        count: counts[key]!,
        skill: skills.contains(key),
        running: running.contains(key),
        memory: key.startsWith('m:'),
      ),
  ];
  return [
    ...items.where((item) => item.skill),
    ...items.where((item) => item.memory),
    ...items.where((item) => !item.skill && !item.memory),
  ];
}

/// What a run used, in words: skills by their name, the memory tool, and
/// every other tool counted by kind in Desktop's order («github-pr-workflow
/// · memoria · 3 comandos»). Never a tool id. One summary for a turn's
/// folded line and for the legacy activity group.
List<String> toolRunSummaryParts(Strings s, List<ToolRunSummaryItem> used) => [
  for (final item in used)
    if (item.skill) item.label,
  if (used.any((item) => item.memory)) s.mp1215MemoryChip,
  ...toolRunSummary(s, [
    for (final item in used)
      if (!item.skill && !item.memory)
        for (var call = 0; call < item.count; call++) item.label,
  ]),
];

// ─────────────────────────────────────────────────────────────────────────────
// mp1215 · Marca «Guardado en memoria»
// ─────────────────────────────────────────────────────────────────────────────

/// Hermes Desktop's «legendary» memory chrome (gold→purple), tuned per theme.
final class MemoryLegendaryPalette {
  const MemoryLegendaryPalette._({
    required this.from,
    required this.to,
    required this.icon,
    required this.meta,
  });

  final Color from;
  final Color to;
  final Color icon;
  final Color meta;

  static MemoryLegendaryPalette of(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return dark
        ? const MemoryLegendaryPalette._(
            from: Color(0xFFF2C766),
            to: Color(0xFFB79CFF),
            icon: Color(0xFFD9B27A),
            meta: Color(0xFFC3AEEF),
          )
        : const MemoryLegendaryPalette._(
            from: Color(0xFFA86F00),
            to: Color(0xFF6E43D6),
            icon: Color(0xFF8E5FB0),
            meta: Color(0xFF6F4FB8),
          );
  }

  Shader shader(Rect bounds) => LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    colors: [from, Color.lerp(from, to, 0.5)!, to],
  ).createShader(bounds);
}

/// Texto de la marca según lo que dice la propia llamada.
String memoryWriteLabel(Strings s, MemoryWrite write) =>
    switch ((write.action, write.userTarget)) {
      (MemoryWriteAction.add, false) => s.mp1215SavedToMemory,
      (MemoryWriteAction.add, true) => s.mp1215SavedToProfile,
      (MemoryWriteAction.replace, false) => s.mp1215MemoryUpdated,
      (MemoryWriteAction.replace, true) => s.mp1215ProfileUpdated,
      (MemoryWriteAction.remove, false) => s.mp1215RemovedFromMemory,
      (MemoryWriteAction.remove, true) => s.mp1215RemovedFromProfile,
    };

/// Marca compacta de una escritura de memoria que aterrizó: cerebro y título
/// en dorado→violeta y, si la llamada lo trae, el texto guardado (dos líneas,
/// desplegable). Estática: sin brillo animado, nada que respetar en
/// «reducir movimiento».
class MemorySavedMarker extends StatefulWidget {
  const MemorySavedMarker({required this.write, super.key});

  final MemoryWrite write;

  @override
  State<MemorySavedMarker> createState() => _MemorySavedMarkerState();
}

class _MemorySavedMarkerState extends State<MemorySavedMarker> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    final palette = MemoryLegendaryPalette.of(context);
    final label = memoryWriteLabel(s, widget.write);
    final preview = widget.write.preview;
    const previewStyle = TextStyle(fontSize: 12, height: 1.35);
    return LayoutBuilder(
      builder: (context, constraints) {
        var overflows = false;
        if (preview != null) {
          final painter = TextPainter(
            text: TextSpan(text: preview, style: previewStyle),
            maxLines: 2,
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout(maxWidth: math.max(0, constraints.maxWidth - 22));
          overflows = painter.didExceedMaxLines;
          painter.dispose();
        }
        final canToggle = overflows;
        void toggle() => setState(() => _expanded = !_expanded);
        return Semantics(
          container: true,
          button: canToggle,
          expanded: canToggle ? _expanded : null,
          label: preview == null ? label : '$label. $preview',
          onTap: canToggle ? toggle : null,
          excludeSemantics: true,
          child: InkWell(
            key: const ValueKey('memory-saved-marker'),
            borderRadius: BorderRadius.circular(8),
            onTap: canToggle ? toggle : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Desktop's glyph-shaped glow (drop-shadow), not a
                      // disk behind the icon.
                      ShaderMask(
                        blendMode: BlendMode.srcIn,
                        shaderCallback: palette.shader,
                        // QA 9709: the brain, as Desktop's memory glyph.
                        child: ThinkingGlyph(
                          key: const ValueKey('memory-saved-icon'),
                          size: 16,
                          shadows: [
                            Shadow(
                              color: palette.to.withValues(alpha: 0.45),
                              blurRadius: 5,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: ShaderMask(
                          blendMode: BlendMode.srcIn,
                          shaderCallback: palette.shader,
                          child: Text(
                            label,
                            key: const ValueKey('memory-saved-label'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (preview != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 22, top: 2),
                      child: Text(
                        preview,
                        key: const ValueKey('memory-saved-preview'),
                        maxLines: _expanded ? null : 2,
                        overflow: _expanded
                            ? TextOverflow.visible
                            : TextOverflow.ellipsis,
                        style: previewStyle.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                  if (canToggle)
                    Padding(
                      padding: const EdgeInsets.only(left: 22, top: 2),
                      child: Text(
                        _expanded ? s.mp1215ShowLess : s.mp1215ShowMore,
                        key: const ValueKey('memory-saved-toggle'),
                        style: TextStyle(fontSize: 11, color: palette.meta),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Las marcas de memoria de una tanda, en su orden; nada si no hay ninguna.
Widget memorySavedMarkers(
  Iterable<MemoryWrite> writes, {
  EdgeInsetsGeometry padding = EdgeInsets.zero,
}) {
  final list = writes.toList(growable: false);
  if (list.isEmpty) return const SizedBox.shrink();
  return Padding(
    padding: padding,
    child: Column(
      key: const ValueKey('memory-saved-markers'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [for (final write in list) MemorySavedMarker(write: write)],
    ),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// ThinkingTraceCard — UNA tarjeta por respuesta/run con el progreso agregado
// ─────────────────────────────────────────────────────────────────────────────

enum ChatTraceEventKind { reasoning, tool, skill }

/// Un evento agregado del trace de pensamiento/herramientas.
class ChatTraceEvent {
  final String id;
  final String label;
  String status; // running | completed | finished | failed | error
  final String emoji;
  final ChatTraceEventKind kind;

  /// Vista previa REAL del argumento de la herramienta (query, ruta, comando…)
  /// tal como la mandó el agente en `tool.started`. Pertenece exclusivamente a
  /// la tarjeta técnica del chat: Modo Voz nunca la muestra ni la pronuncia
  /// porque puede contener rutas, comandos o secretos. Vacío si no viene.
  final String preview;

  /// Detalle SEGURO del paso (ejecutable, nombre de archivo, host…) y sus
  /// tiempos medidos, cuando el trace los trae. Alimentan las mismas filas
  /// «✓ terminal · date  0.7 s» del panel en vivo.
  final String? detail;
  final DateTime? startedAt;
  final Duration? duration;

  /// The gateway's own label of an MCP or connector call, when it sent one.
  final String? title;

  /// What a running call reports of its progress (`42% · refining mesh`).
  final String? progress;

  /// mp1215: the write a `memory` call describes, as projected from the
  /// gateway's own args/result. Only [MemoryWrite.landed] earns a marker.
  final MemoryWrite? memory;

  /// What the finished tool left to review (a file diff, terminal output),
  /// when the server sent it. Rendered only inside the unfolded trace.
  final ToolOutputRecord? output;

  ChatTraceEvent({
    required this.id,
    required this.label,
    required this.status,
    this.emoji = '🔧',
    this.preview = '',
    this.kind = ChatTraceEventKind.tool,
    this.detail,
    this.startedAt,
    this.duration,
    this.title,
    this.progress,
    this.memory,
    this.output,
  });

  bool get isDone => status == 'completed' || status == 'finished';

  /// A `memory` write the gateway confirmed: settled, not failed, landed.
  bool get memoryLanded =>
      isDone && !isFailed && memory?.landed == true && isMemoryTool(label);
  bool get isFailed => status == 'failed' || status == 'error';
}

/// How long the thought at [index] lasted by the clock: until the step after
/// it began. Null when either start is unknown.
Duration? _untilNext(List<ChatTraceEvent> events, int index) {
  final start = events[index].startedAt;
  if (start == null || index + 1 >= events.length) return null;
  final next = events[index + 1].startedAt;
  if (next == null || next.isBefore(start)) return null;
  return measuredActivityDuration(next.difference(start));
}

/// A gateway may retain both a partial thought and its complete snapshot in
/// one turn. Coalesce those presentation copies, retaining the first key so
/// an open disclosure is not remounted. The authoritative trace/copy stays
/// unchanged; distinct thoughts and every tool keep their place.
List<ChatTraceEvent> coalesceTurnThoughts(Iterable<ChatTraceEvent> source) {
  final result = <ChatTraceEvent>[];
  final exact = <String, int>{};
  final ids = <String, int>{};
  int? previousThought;
  for (final event in source) {
    if (event.kind != ChatTraceEventKind.reasoning) {
      result.add(event);
      continue;
    }
    final text = event.preview.trim();
    var at = ids[event.id] ?? exact[text];
    if (at == null && previousThought != null) {
      final previous = result[previousThought].preview.trim();
      // Different IDs can be successive snapshots. Do not infer sameness
      // from a short generic prefix such as «Voy a revisar».
      if (math.min(previous.length, text.length) >= 64 &&
          (text.startsWith(previous) || previous.startsWith(text))) {
        at = previousThought;
      }
    }
    if (at == null || text.isEmpty) {
      at = result.length;
      result.add(event);
    } else {
      final previous = result[at];
      result[at] = ChatTraceEvent(
        id: previous.id,
        label: event.label,
        status: event.status,
        emoji: event.emoji,
        kind: ChatTraceEventKind.reasoning,
        preview: text.length >= previous.preview.trim().length
            ? event.preview
            : previous.preview,
        detail: event.detail,
        startedAt: previous.startedAt ?? event.startedAt,
        duration: event.duration ?? previous.duration,
        title: event.title,
      );
    }
    ids[event.id] = at;
    exact[text] = at;
    previousThought = at;
  }
  return result;
}

/// Desenlace de un trace de herramientas, una vez clasificado el conjunto de
/// pasos. Separa "falló un paso pero el turno se recuperó" (ruido interno, no
/// accionable) de "el turno terminó en error" (sí accionable). Evita que un
/// `execute_code · failed` seguido de un `completed` pinte toda la tarjeta de
/// rojo como si la respuesta hubiera fallado.
enum TraceOutcome {
  /// El run sigue trabajando.
  working,

  /// El usuario detuvo el turno.
  stopped,

  /// Terminó sin ningún fallo.
  completed,

  /// Hubo algún fallo intermedio pero también pasos completados: el agente
  /// reintentó y siguió adelante. No es un error final.
  recovered,

  /// Terminó y solo hubo fallos (nada completado): error real y bloqueante.
  failed,
}

/// Clasifica el desenlace de un trace a partir de sus eventos y de si el run
/// sigue activo. Función pura para poder testearla sin construir widgets.
TraceOutcome traceOutcome({
  required List<ChatTraceEvent> events,
  required bool active,
  bool stopped = false,
}) {
  if (stopped) return TraceOutcome.stopped;
  if (active) return TraceOutcome.working;
  final anyFailed = events.any((e) => e.isFailed);
  if (!anyFailed) return TraceOutcome.completed;
  final anyDone = events.any((e) => e.isDone);
  // Falló algo: si además hay pasos completados, el turno se recuperó.
  return anyDone ? TraceOutcome.recovered : TraceOutcome.failed;
}

/// Tarjeta única y colapsable que agrega el progreso de herramientas de la
/// respuesta/run activo. Sustituye al apilado de líneas `terminal — done`
/// (PRIORIDAD 2): los eventos actualizan ESTA tarjeta, no crean mensajes.
class ThinkingTraceCard extends StatefulWidget {
  static const double statusIconSize = 17;
  static const double statusFontSize = 12;
  static const double statusLetterSpacing = 0.35;

  final List<ChatTraceEvent> events;

  /// true mientras el run/respuesta sigue trabajando (muestra pulso).
  final bool active;

  /// Texto de cabecera cuando está activo y aún sin herramientas (p.ej.
  /// "Conectando…", "Pensando…", "Ejecutando…").
  final String headline;

  /// Estado vivo del pipeline, usado para elegir el icono y su color.
  final CompanionMood? activeMood;

  /// El runtime está bloqueado esperando una aclaración o aprobación.
  final bool waitingForUser;

  /// El usuario interrumpió este turno.
  final bool stopped;

  final Duration? duration;
  final int delegatedCount;

  /// The delegated children of this finished turn (L9, as T3): their cards
  /// go inside the folded «Trabajó ›». Empty while live: the live cards
  /// read the scope.
  final List<SubagentActivity> subagents;

  /// Sin [headerBuilder], el estado vivo del turno lo cuenta la pastilla de
  /// actividad: mientras [active] la tarjeta no pinta NADA (ni fila de estado
  /// ni shimmer) y solo aparece, plegada, cuando el turno termina.
  final bool liveInPill;

  /// ct1215: the turn inside the transcript. The caller places the two
  /// parts: `summary` is the line under the message's name (the live status
  /// while [active], the folded «Pensó durante 9s · 3 comandos» afterwards)
  /// and `details` the loose lines below it (the thought being written, the
  /// tool in hand and the plan in flight while [active]; the task line and
  /// whatever the reader opened afterwards).
  final Widget Function(BuildContext context, Widget summary, Widget details)?
  headerBuilder;

  /// Content owned by one exact tool row, keyed by [ChatTraceEvent.id].
  final Map<String, Widget> rowAttachments;

  /// Q9-CHAT5 v2 (the owner, the reference video): with a [headerBuilder], the
  /// turn is told as one card per finished step ([TurnStepCards]), live and
  /// settled; what is live (the step in hand, a thought being written) is
  /// the pills' above the composer (`LiveTurnPills`), so nothing of it sits
  /// under the name. Off: the transcript lines of mocks 137 A and 138 v2.
  final bool stepCards;

  const ThinkingTraceCard({
    required this.events,
    required this.active,
    this.headline = 'Pensando…',
    this.delegatedCount = 0,
    this.subagents = const [],
    this.activeMood,
    this.waitingForUser = false,
    this.stopped = false,
    this.duration,
    this.liveInPill = false,
    this.headerBuilder,
    this.rowAttachments = const {},
    this.stepCards = false,
    super.key,
  });

  @override
  State<ThinkingTraceCard> createState() => _ThinkingTraceCardState();
}

String _cleanTraceStatus(String value) {
  final trimmed = value.trim();
  var clean = trimmed;
  while (clean.endsWith('.') || clean.endsWith('…')) {
    clean = clean.substring(0, clean.length - 1).trimRight();
  }
  return clean.isEmpty ? trimmed : clean;
}

/// Transición vertical inspirada en fresh-lizard-20, pero gobernada por el
/// estado real del run. No cicla frases inventadas: cada cambio corresponde a
/// connecting / thinking / tools / streaming / completed / failed.
class _TraceStatusWord extends StatelessWidget {
  const _TraceStatusWord({
    required this.label,
    required this.color,
    required this.reduceMotion,
  });

  final String label;
  final Color color;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final cleanLabel = _cleanTraceStatus(label);
    final childKey = ValueKey<String>('trace-status-$cleanLabel');
    final text = Text(
      cleanLabel,
      key: childKey,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: color,
        fontSize: ThinkingTraceCard.statusFontSize,
        fontWeight: FontWeight.w700,
        letterSpacing: ThinkingTraceCard.statusLetterSpacing,
      ),
    );

    final content = reduceMotion
        ? Align(alignment: Alignment.centerLeft, child: text)
        : AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            reverseDuration: const Duration(milliseconds: 140),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            layoutBuilder: (currentChild, previousChildren) => Stack(
              alignment: Alignment.centerLeft,
              children: <Widget>[...previousChildren, ?currentChild],
            ),
            transitionBuilder: (child, animation) {
              final incoming = child.key == childKey;
              final slide = Tween<Offset>(
                begin: incoming
                    ? const Offset(0, 0.62)
                    : const Offset(0, -0.62),
                end: Offset.zero,
              ).animate(animation);
              return FadeTransition(
                opacity: animation,
                child: SlideTransition(position: slide, child: child),
              );
            },
            child: text,
          );

    return SizedBox(
      key: const ValueKey('trace-status-viewport'),
      height: 26,
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.transparent,
            Colors.white,
            Colors.white,
            Colors.transparent,
          ],
          stops: [0, 0.18, 0.82, 1],
        ).createShader(bounds),
        child: ClipRect(child: content),
      ),
    );
  }
}

class _TraceStateIcon extends StatefulWidget {
  const _TraceStateIcon({
    required this.icon,
    required this.color,
    required this.animate,
  });

  /// Null: the thinking glyph ([ThinkingGlyph]).
  final IconData? icon;
  final Color color;
  final bool animate;

  @override
  State<_TraceStateIcon> createState() => _TraceStateIconState();
}

class _TraceStateIconState extends State<_TraceStateIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
    value: 0.5,
  );
  late final Animation<double> _scale = Tween<double>(
    begin: 0.94,
    end: 1.04,
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _TraceStateIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animate != widget.animate) _syncAnimation();
  }

  void _syncAnimation() {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (widget.animate && !reduceMotion) {
      _controller.repeat(reverse: true);
    } else {
      _controller
        ..stop()
        ..value = 0.5;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const key = ValueKey('thinking-trace-state-icon');
    final glyph = widget.icon;
    final Widget icon = glyph == null
        ? ThinkingGlyph(
            key: key,
            color: widget.color,
            size: ThinkingTraceCard.statusIconSize,
          )
        : Icon(
            glyph,
            key: key,
            color: widget.color,
            size: ThinkingTraceCard.statusIconSize,
          );
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (!widget.animate || reduceMotion) return icon;
    return ScaleTransition(scale: _scale, child: icon);
  }
}

/// Hermes Desktop's `formatElapsed` (components/chat/activity-timer.ts):
/// "12s" under a minute, "m:ss" from there.
String formatThoughtDuration(Duration duration) {
  final seconds = duration.inSeconds;
  if (seconds < 60) return '${seconds}s';
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

class _ThinkingTraceCardState extends State<ThinkingTraceCard> {
  /// null = expansión automática (expandido mientras hay una herramienta en
  /// curso, colapsado cuando todas terminan). Un toque del usuario fija un
  /// valor explícito que manda a partir de entonces.
  bool? _userExpanded;

  /// The live run opened from its header (Desktop's ToolRun, open).
  bool _runOpen = false;

  /// True once the card has been on screen for a frame: from then on a
  /// block that appears slides in (Desktop's enter animation); the ones
  /// painted with the card do not.
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _shown = true);
  }

  /// Desenlace del trace: distingue "falló un paso pero el turno se recuperó"
  /// (ruido interno, no accionable) de "el turno terminó en error" (accionable).
  TraceOutcome get _outcome => traceOutcome(
    events: widget.events,
    active: widget.active,
    stopped: widget.stopped,
  );

  /// Estado de expansión efectivo: colapsada por defecto (la línea de resumen
  /// ya informa del progreso en vivo); solo el toque del usuario la expande.
  /// U-01 (spec 028): el auto-expand/colapso durante la ejecución mareaba y
  /// violaba la regla del ThinkingCard (colapsado salvo petición explícita).
  bool get _expanded => _userExpanded ?? widget.rowAttachments.isNotEmpty;

  /// Pasos que el usuario debe ver: sin las herramientas puente de Hermes.
  List<ChatTraceEvent> get _visibleEvents => widget.events
      .where(
        (event) =>
            event.kind == ChatTraceEventKind.reasoning ||
            !isInternalActivityLabel(event.label),
      )
      .toList(growable: false);

  /// The steps that count for the folded summary: settled ones only
  /// (done/failed). A call still without a result may belong to a turn
  /// another surface is running, and passive observation must not
  /// reconstruct its tools.
  Iterable<ChatTraceEvent> get _settledToolSteps => _visibleEvents.where(
    (event) =>
        event.kind != ChatTraceEventKind.reasoning &&
        (event.isDone || event.isFailed),
  );

  static ({String label, bool skill, String? detail, bool running})
  _summaryStep(ChatTraceEvent event) => (
    label: event.label,
    skill: event.kind == ChatTraceEventKind.skill,
    detail: event.detail,
    running: false,
  );

  /// mp1215: memory writes of this block that the gateway confirmed.
  Iterable<MemoryWrite> get _landedMemory => _visibleEvents
      .where((event) => event.memoryLanded)
      .map((event) => event.memory!);

  String get _summary {
    final s = Strings.of(context);
    if (widget.active) {
      if (widget.events.isEmpty) return widget.headline;
      final current = widget.events.lastWhere(
        (event) => !event.isDone && !event.isFailed,
        orElse: () => widget.events.last,
      );
      return switch (current.kind) {
        ChatTraceEventKind.reasoning => s.chatActivityThinking,
        ChatTraceEventKind.tool => s.chatActivityRunningTool,
        ChatTraceEventKind.skill => s.chatActivityRunningSkill,
      };
    }
    // Hermes Desktop has one label for a finished block, with or without
    // tools (components/assistant-ui/thread/message-parts.tsx): watched live
    // it reports the measured time ("Thought for 1:12", `formatElapsed`),
    // under a second "Thought briefly", and reopened from history — where no
    // time was measured — plain "Thought". Failed/recovered/stopped keep
    // their own outcome.
    switch (_outcome) {
      case TraceOutcome.stopped:
        return s.cevTraceStopped;
      case TraceOutcome.failed:
        return s.cevTraceFailed;
      case TraceOutcome.recovered:
        return s.cevTraceRecovered;
      case TraceOutcome.working:
      case TraceOutcome.completed:
        final duration = measuredActivityDuration(widget.duration);
        if (duration == null) return s.chatActivityThought;
        if (duration < const Duration(seconds: 1)) {
          return s.chatActivityThoughtBriefly;
        }
        return s.chatActivityThoughtForDuration(
          formatThoughtDuration(duration),
        );
    }
  }

  /// A null icon is the thinking glyph ([ThinkingGlyph]).
  ({IconData? icon, Color color, bool animate}) _indicatorSpec(
    HermesThemeColors colors,
  ) {
    if (!widget.active) {
      return switch (_outcome) {
        TraceOutcome.stopped => (
          icon: HIcons.stop_circle,
          color: colors.textSecondary,
          animate: false,
        ),
        TraceOutcome.recovered => (
          icon: HIcons.warning_amber_rounded,
          color: colors.warning,
          animate: false,
        ),
        TraceOutcome.failed => (
          icon: HIcons.error_outline,
          color: colors.error,
          animate: false,
        ),
        TraceOutcome.working || TraceOutcome.completed => (
          icon: HIcons.check_circle,
          color: colors.success,
          animate: false,
        ),
      };
    }
    if (widget.waitingForUser) {
      return (
        icon: HIcons.help_outline_rounded,
        color: colors.textSecondary,
        animate: false,
      );
    }
    final mood = widget.activeMood ?? CompanionMood.thinking;
    if (mood == CompanionMood.offline) {
      return (
        icon: HIcons.cloud_off_rounded,
        color: colors.warning,
        animate: false,
      );
    }
    if (widget.events.isEmpty) {
      return switch (mood) {
        CompanionMood.connecting || CompanionMood.waiting => (
          icon: HIcons.cloud_queue_rounded,
          color: colors.accent,
          animate: false,
        ),
        CompanionMood.error => (
          icon: HIcons.error_outline,
          color: colors.error,
          animate: false,
        ),
        CompanionMood.success => (
          icon: HIcons.check_circle,
          color: colors.success,
          animate: false,
        ),
        _ => (icon: null, color: colors.textSecondary, animate: true),
      };
    }
    final current = widget.events.lastWhere(
      (event) => !event.isDone && !event.isFailed,
      orElse: () => widget.events.last,
    );
    return switch (current.kind) {
      ChatTraceEventKind.reasoning => (
        icon: null,
        color: colors.textSecondary,
        animate: true,
      ),
      ChatTraceEventKind.tool => (
        icon: HIcons.terminal_rounded,
        color: colors.textSecondary,
        animate: false,
      ),
      ChatTraceEventKind.skill => (
        icon: HIcons.auto_awesome_rounded,
        color: colors.textSecondary,
        animate: false,
      ),
    };
  }

  void _copyTrace() {
    final text = widget.events
        .map(
          (e) => e.preview.trim().isEmpty
              ? '${e.emoji} ${e.label} — ${e.status}'
              : '${e.emoji} ${e.label} — ${e.status}\n  ${e.preview.trim()}',
        )
        .join('\n');
    Clipboard.setData(ClipboardData(text: text));
    HermesHaptics.selection();
  }

  /// Lista de tareas del agente que pertenece a ESTE bloque de actividad (el
  /// del turno que escribió la última `todo_list`), o null.
  AgentTaskList? get _ownedTasks => AgentTaskScope.ownedBy(
    context,
    widget.events.map((event) => (id: event.id, label: event.label)),
  );

  // ── ct1215 · the turn inside the transcript («C1 — como Desktop») ─────────

  /// The task list of a finished turn is open.
  bool _tasksExpanded = false;

  /// «Trabajó X» folds the steps of a finished turn; they start unfolded.
  bool _workedOpen = true;
  bool _inlineOpen = false;
  int _inlineAgents = 0;

  /// Where the pill's clock starts when neither the live scope nor an event
  /// knows it.
  DateTime? _pillStart;
  // Preserve the steps/disclosures across the live→settled parent key change.
  final GlobalKey _stepCardsKey = GlobalKey(
    debugLabel: 'turn-step-cards-owner',
  );

  /// Rows an opened turn lists; older ones are counted («+12 anteriores»).
  static const int _openStepRows = 30;

  /// The steps the turn shows, oldest first: without Hermes' bridge tools
  /// and without the task-list calls, which the list itself tells.
  List<ChatTraceEvent> get _turnEvents => [
    for (final event in _visibleEvents)
      if (event.kind == ChatTraceEventKind.reasoning ||
          !isAgentTaskToolLabel(event.label))
        event,
  ];

  static ActivityStep _turnStep(ChatTraceEvent event) => ActivityStep(
    id: event.id,
    kind: switch (event.kind) {
      ChatTraceEventKind.reasoning => ActivityStepKind.reasoning,
      ChatTraceEventKind.skill => ActivityStepKind.skill,
      ChatTraceEventKind.tool => ActivityStepKind.tool,
    },
    label: event.label,
    status: event.isFailed
        ? ActivityStepStatus.failed
        : event.isDone
        ? ActivityStepStatus.done
        : ActivityStepStatus.running,
    detail: event.detail,
    startedAt: event.startedAt,
    duration: event.duration,
    title: event.title,
  );

  /// One tool of the turn and what hangs from it: the card bound to its
  /// call and, once the turn is opened, what it left to review.
  List<Widget> _toolRows(
    ChatTraceEvent event, {
    DateTime Function()? clock,
    bool outputs = false,
  }) {
    final output = outputs ? toolOutputCard(event.output) : null;
    final attachment = widget.rowAttachments[event.id];
    return [
      TurnToolRow(
        key: ValueKey('thinking-trace-step-${event.id}'),
        step: _turnStep(event),
        clock: clock,
      ),
      if (output != null)
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: 24,
            top: 2,
            bottom: 4,
          ),
          child: output,
        ),
      if (attachment != null)
        KeyedSubtree(
          key: ValueKey('activity-step-attachment-${event.id}'),
          child: attachment,
        ),
    ];
  }

  /// While the turn runs: its status under the name and, in loose lines,
  /// the thought being written, the tool in hand and the plan in flight.
  /// Each of them is replaced in place; the run is never piled up here
  /// (QA 9489) and opens whole once the turn ends.
  Widget _buildLiveTurn(
    BuildContext context,
    Widget Function(BuildContext context, Widget summary, Widget details)
    headerBuilder,
  ) {
    final scope = LiveTurnScope.maybeOf(context);
    final events = _turnEvents;
    ChatTraceEvent? thought;
    ChatTraceEvent? running;
    ChatTraceEvent? latest;
    // The first tool that came after the thought: the thought is over.
    ChatTraceEvent? afterThought;
    for (final event in events.reversed) {
      if (event.kind == ChatTraceEventKind.reasoning) {
        if (thought == null && event.preview.trim().isNotEmpty) thought = event;
        continue;
      }
      if (thought == null) afterThought = event;
      latest ??= event;
      if (running == null && !event.isDone && !event.isFailed) running = event;
    }
    // Mock 137 A: «Pensando…» only while it is the newest thing in the
    // turn (the gateway keeps a thought «running» until the turn ends, see
    // ActivitySnapshot.splitSteps); then «Pensamiento · 4 s», timed up to
    // the step that followed it.
    final thoughtLive =
        thought != null &&
        afterThought == null &&
        !thought.isDone &&
        !thought.isFailed;
    final thoughtStart = thought?.startedAt;
    final nextStart = afterThought?.startedAt;
    final thoughtTime =
        thought?.duration ??
        (thoughtStart != null &&
                nextStart != null &&
                !nextStart.isBefore(thoughtStart)
            ? nextStart.difference(thoughtStart)
            : null);
    final inHand = running ?? latest;
    final tools = [
      for (final event in events)
        if (event.kind != ChatTraceEventKind.reasoning) event,
    ];
    // Desktop's ToolRun: a run of two or more calls gets a header that says
    // what it used; closed it shows only the call in hand (Desktop's
    // ticker), open every call of the run.
    final runHeader = tools.length >= 2;
    final shownTools = runHeader && _runOpen
        ? tools
        : [
            for (final event in tools)
              if (identical(event, inHand) ||
                  widget.rowAttachments.containsKey(event.id))
                event,
          ];
    final folded = [
      for (final event in tools)
        if (!identical(event, inHand)) event,
    ];
    final foldedTime = folded.fold(
      Duration.zero,
      (total, event) => total + (event.duration ?? Duration.zero),
    );
    final s = Strings.of(context);
    // The plan in flight belongs to the turn in flight; a card on its own
    // (no chat around it) falls back to the list its steps own.
    final tasks = scope != null ? scope.status.tasks : _ownedTasks;
    // QA 9709 (the owner): «● Pensando · 3s» under the name and «● Pensando… · 1 s
    // · …» below it. While the thought is live and the status would only
    // say «Pensando», the thought's line (mock 137 A) is the one row; the
    // turn's own timer stays on the island.
    final statusRepeatsThought =
        thoughtLive &&
        turnStatusOnlyThinking(
          s,
          scope?.status ?? LiveTurnStatus.idle,
          fallbackState: _summary,
        );
    return headerBuilder(
      context,
      statusRepeatsThought
          ? const SizedBox.shrink(key: ValueKey('turn-status-yields'))
          : TurnStatusLine(fallbackState: _summary),
      Column(
        key: const ValueKey('thinking-trace-live'),
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (thought != null)
            TurnEnter(
              key: ValueKey('turn-enter-thought-${thought.id}'),
              animationKey: 'thought-${thought.id}',
              enabled: _shown,
              child: ThinkingLine(
                key: ValueKey('turn-thought-${thought.id}'),
                text: thought.preview,
                live: thoughtLive,
                startedAt: thought.startedAt,
                duration: thoughtLive ? null : thoughtTime,
                clock: scope?.clock,
              ),
            ),
          if (runHeader)
            // Mock 138 v2: the calls already made fold into «2 herramientas
            // · 7s»; only the call in hand has a line of its own. One line,
            // like Desktop's truncated run header: the live turn never
            // grows with the run.
            TurnFoldLine(
              key: const ValueKey('turn-run-header'),
              maxLines: 1,
              leading: HIcons.format_list_bulleted_rounded,
              lead: s.tk140ToolsCount(folded.length),
              label: foldedTime.inSeconds == 0
                  ? ''
                  : formatActivityElapsed(foldedTime),
              semanticsLabel: foldedTime.inSeconds == 0
                  ? s.tk140ToolsCount(folded.length)
                  : '${s.tk140ToolsCount(folded.length)}, '
                        '${s.tk140SecondsSpoken(foldedTime.inSeconds)}',
              expanded: _runOpen,
              onTap: () {
                HermesHaptics.selection();
                setState(() => _runOpen = !_runOpen);
              },
            ),
          for (final event in shownTools)
            TurnEnter(
              key: ValueKey('turn-enter-step-${event.id}'),
              animationKey: 'step-${event.id}',
              enabled: _shown,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: _toolRows(event, clock: scope?.clock),
              ),
            ),
          if (tasks != null && tasks.isNotEmpty) TurnTasksLive(tasks: tasks),
          memorySavedMarkers(
            _landedMemory,
            padding: const EdgeInsets.only(top: 2),
          ),
        ],
      ),
    );
  }

  /// Q9-CHAT5 v2 ([ThinkingTraceCard.stepCards]): the turn as one card per
  /// finished step, under the name and before the reply, live and settled
  /// alike (the owner's decision 2: the cards stay). A tool still running and a
  /// thought still being written normally belong to the live presenter.
  /// When liveInPill is false (QA9715 chat), reasoning has one transcript
  /// disclosure; phase/clock are the header's. Attachments remain visible.
  Widget _buildStepCardsTurn(
    BuildContext context,
    Widget Function(BuildContext context, Widget summary, Widget details)
    headerBuilder,
    AgentTaskList? ownedTasks,
  ) {
    final s = Strings.of(context);
    final lang = Localizations.localeOf(context).languageCode;
    final scope = LiveTurnScope.maybeOf(context);
    final source = _turnEvents;
    final events = coalesceTurnThoughts(source);
    final last = source.lastOrNull;
    ChatTraceEvent? newest;
    // A tool following a thought ends that thought's live presentation even
    // if the gateway retains status=running on its earlier snapshot.
    if (last != null && last.kind == ChatTraceEventKind.reasoning) {
      final text = last.preview.trim();
      for (final event in events.reversed) {
        if (event.kind != ChatTraceEventKind.reasoning) continue;
        final candidate = event.preview.trim();
        if (event.id == last.id ||
            candidate == text ||
            (math.min(candidate.length, text.length) >= 64 &&
                (candidate.startsWith(text) || text.startsWith(candidate)))) {
          newest = event;
          break;
        }
      }
    }
    bool live(ChatTraceEvent event) =>
        widget.active &&
        !event.isDone &&
        !event.isFailed &&
        (event.kind != ChatTraceEventKind.reasoning ||
            identical(event, newest));
    Widget? attachmentOf(ChatTraceEvent event) =>
        switch (widget.rowAttachments[event.id]) {
          final attachment? => KeyedSubtree(
            key: ValueKey('activity-step-attachment-${event.id}'),
            child: attachment,
          ),
          null => null,
        };
    final entries = <TurnStepCardEntry>[];
    final running = <Widget>[];
    // A thought the gateway did not time lasted until the next step began.
    final thoughtTimes = <String, Duration>{
      for (var i = 0; i < events.length; i++)
        if (events[i].kind == ChatTraceEventKind.reasoning)
          events[i].id:
              ?(measuredActivityDuration(events[i].duration) ??
              _untilNext(events, i)),
    };
    for (final event in events) {
      // Confirmed writes have one actionable receipt after the reply.
      // Pending/failed calls keep their ordinary activity/error row.
      if (event.memoryLanded) {
        if (attachmentOf(event) case final attachment?) running.add(attachment);
        // While the turn runs, the live window also shows the write that
        // landed (brain row, «Guardado en memoria»); once it ends only the
        // receipt after the reply remains.
        if (widget.active && (scope?.inlineActivity ?? false)) {
          entries.add(_liveMemoryEntry(event, scope?.clock));
        }
        continue;
      }
      if (live(event)) {
        if (widget.active &&
            (scope?.inlineActivity ?? false) &&
            isMemoryTool(event.label)) {
          entries.add(_liveMemoryEntry(event, scope?.clock));
          continue;
        }
        if (!widget.liveInPill &&
            event.kind == ChatTraceEventKind.reasoning &&
            event.preview.trim().isNotEmpty) {
          entries.add(
            TurnStepCardEntry(
              id: event.id,
              kind: TurnStepCardKind.thought,
              title: s.litThoughtRow,
              semanticsLabel: s.litThoughtRow,
              running: true,
              text: event.preview,
              opened: TurnReasoningQuote(
                text: event.preview,
                live: true,
                lines: 6,
              ),
            ),
          );
        }
        // A memory write in flight has its receipt after the reply: it is not
        // a step of the bar.
        if (!widget.liveInPill &&
            event.kind != ChatTraceEventKind.reasoning &&
            event.memory == null &&
            !isMemoryTool(event.label)) {
          // The call in hand is part of the turn's summary bar, said as in
          // progress; its attachment still sits below the bar.
          final step = _turnStep(event);
          final title = activityStepTitle(s, step);
          entries.add(
            TurnStepCardEntry(
              id: event.id,
              kind: TurnStepCardKind.tool,
              title: title,
              detail: step.detail,
              running: true,
              startedAt: step.startedAt,
              clock: scope?.clock,
              toolName: event.label,
              progress: event.progress,
              semanticsLabel: [
                title,
                ?step.detail,
                s.stepsBarStatusRunning,
                ?event.progress,
              ].join(', '),
              attachment: attachmentOf(event),
            ),
          );
          continue;
        }
        if (attachmentOf(event) case final attachment?) running.add(attachment);
        continue;
      }
      if (event.kind == ChatTraceEventKind.reasoning) {
        final text = event.preview.trim();
        if (text.isEmpty) continue;
        final took = thoughtTimes[event.id];
        final seconds = took?.inSeconds;
        final brief = seconds != null && seconds < 1;
        final title = brief
            ? s.chatActivityThoughtBriefly
            : s.chatActivityThought;
        entries.add(
          TurnStepCardEntry(
            id: event.id,
            kind: TurnStepCardKind.thought,
            title: title,
            semanticsLabel: seconds == null || brief
                ? title
                : s.livePThought(thinkingTime(s, took!)),
            durationText: seconds == null || brief
                ? null
                : thinkingTime(s, took!),
            duration: took,
            // Closed as T3 draws it (vivo-1458: always).
            opened: TurnReasoningQuote(text: text),
          ),
        );
        continue;
      }
      if (!event.isDone && !event.isFailed) {
        // A turn this device stopped keeps the step it cut short, said as
        // stopped, never done (REVIEW gint67 r1).
        if (widget.stopped) {
          final step = _turnStep(event);
          final title = activityStepTitle(s, step);
          final stopped = s.cevTraceStopped;
          entries.add(
            TurnStepCardEntry(
              id: event.id,
              kind: TurnStepCardKind.outcome,
              title: title,
              detail: step.detail,
              icon: HIcons.stop_circle_outlined,
              // A cut-short call is never «completado»: the bar words it as
              // failed, and the outcome after it says «detenido».
              failed: true,
              toolName: event.label,
              semanticsLabel: [title, ?step.detail, stopped].join(', '),
              opened: toolOutputCard(event.output),
              attachment: attachmentOf(event),
            ),
          );
          continue;
        }
        // Otherwise settled steps only, as the folded summary
        // ([_settledToolSteps]): a call still without a result may belong
        // to a turn another surface is running, and passive observation
        // must not reconstruct its tools (gint67, «actividad pasiva»).
        if (attachmentOf(event) case final attachment?) running.add(attachment);
        continue;
      }
      final step = _turnStep(event);
      final title = activityStepTitle(s, step);
      final measured = measuredActivityDuration(step.duration);
      final duration = measured == null || measured.inSeconds < 1
          ? null
          : formatStepDuration(measured, languageCode: lang);
      entries.add(
        TurnStepCardEntry(
          id: event.id,
          kind: TurnStepCardKind.tool,
          title: title,
          detail: step.detail,
          failed: event.isFailed,
          toolName: event.label,
          memory: event.memory,
          durationText: duration,
          duration: step.duration,
          semanticsLabel: [
            title,
            ?step.detail,
            event.isFailed ? s.liveStepFailed : s.liveStepDone,
            ?duration,
          ].join(', '),
          opened: toolOutputCard(event.output),
          attachment: attachmentOf(event),
        ),
      );
    }
    // How the turn ended when it did not end well: stopped, failed or
    // recovered keep their outcome in words, as the folded summary said it
    // (gint67, «historial fallido»: never the colour alone).
    final outcomeIcon = widget.active
        ? null
        : switch (_outcome) {
            TraceOutcome.stopped => HIcons.stop_circle_outlined,
            TraceOutcome.failed => HIcons.error_outline_rounded,
            TraceOutcome.recovered => HIcons.warning_amber_rounded,
            TraceOutcome.working || TraceOutcome.completed => null,
          };
    if (outcomeIcon != null) {
      // In words of its own: the folded line's «· ver detalles» invited a
      // tap this card does not take; the steps above hold the detail.
      final outcome = switch (_outcome) {
        TraceOutcome.failed => s.q9TurnOutcomeFailed,
        TraceOutcome.recovered => s.q9TurnOutcomeRecovered,
        _ => _cleanTraceStatus(_summary),
      };
      entries.add(
        TurnStepCardEntry(
          id: 'outcome',
          kind: TurnStepCardKind.outcome,
          title: outcome,
          failed: _outcome == TraceOutcome.failed,
          icon: outcomeIcon,
          semanticsLabel: outcome,
        ),
      );
    }
    if (scope?.inlineActivity ?? false) {
      final status = scope!.status;
      final current = status.step;
      if (widget.active) {
        _inlineAgents = math.max(_inlineAgents, status.delegatedCount);
      }
      final tools = entries.where((entry) => entry.isToolStep).toList();
      final summaryActions = [
        for (final entry in tools)
          (
            tool: entry.toolName,
            target: entry.detail,
            failed: entry.failed,
            duration: entry.duration,
          ),
      ];
      final said = current == null
          ? (status.headline == s.chaPipelineStreaming
                ? s.livePWriting
                : status.headline ?? s.chaPipelineThinking)
          : isTurnAgentTool(current.label) && status.delegatedCount > 0
          ? s.chatLiveDelegating(status.delegatedCount)
          : [
              activityStepTitle(s, current),
              ?(current.commandLine ?? current.detail),
            ].join(' ');
      // L9 (v61: the live line is never empty): a step with no name (the
      // plugin sends `name:''` on some events) or a blank headline says
      // «Trabajando», so no second line is drawn with only its icon.
      final words = said.trim().isEmpty ? s.roomStateWorking : said;
      final activityLabel = widget.active
          ? status.noActivityHint
                ? s.chaTurnStillWorking
                : status.waitingForUser
                ? (scope.approvalTool == null
                      ? s.liveWaitingForUser
                      : s.adkWaiting)
                : current == null &&
                      status.delegatedCount > 0 &&
                      (status.headline == null ||
                          status.headline == s.chaPipelineThinking)
                ? s.chatLiveWaitingDelegates
                : words
          : inlineTurnSummary(
              s,
              summaryActions,
              duration: widget.duration,
              agentCount: math.max(_inlineAgents, widget.delegatedCount),
            );
      final label = !widget.active && outcomeIcon != null
          ? '${entries.last.title} · $activityLabel'
          : activityLabel;
      // The same line with its counts abbreviated, for a row too narrow
      // for the whole one.
      final compactSummary = widget.active
          ? null
          : inlineTurnSummary(
              s,
              summaryActions,
              duration: widget.duration,
              agentCount: math.max(_inlineAgents, widget.delegatedCount),
              compact: true,
            );
      final compactLabel = compactSummary == null
          ? null
          : outcomeIcon != null
          ? '${entries.last.title} · $compactSummary'
          : compactSummary;
      // The approved live look (9 nov): while it runs the card says
      // «Trabajando»; what is being done is in the window of actions under
      // it, and the full words stay in the card's spoken label. States that
      // carry other information (waiting, delegates, writing) keep theirs.
      final saysWhatItDoes =
          status.noActivityHint ||
          status.waitingForUser ||
          (current == null &&
              (status.delegatedCount > 0 ||
                  status.headline == s.chaPipelineStreaming)) ||
          (current != null &&
              isTurnAgentTool(current.label) &&
              status.delegatedCount > 0);
      final shownLabel = widget.active && !saysWhatItDoes
          ? s.roomStateWorking
          : label;
      // What the row is doing, as one of the chat's ten icons.
      final liveGlyph = status.noActivityHint || status.waitingForUser
          ? ChatLiveGlyph.reasoning
          : current == null
          ? (status.delegatedCount > 0 &&
                    (status.headline == null ||
                        status.headline == s.chaPipelineThinking)
                ? ChatLiveGlyph.parallelTools
                : status.headline == s.chaPipelineStreaming
                ? ChatLiveGlyph.responseStream
                : ChatLiveGlyph.reasoning)
          : isTurnAgentTool(current.label) && status.delegatedCount > 0
          ? ChatLiveGlyph.delegateTask
          : chatLiveGlyphForTool(current.label);
      final details = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          TurnStepCards(
            entries: entries,
            detailsOnly: true,
            showAttachments: false,
          ),
          // L9 (T3): once the turn ends its subagents fold with the rest
          // under «Trabajó ›», their time still. No «›»: the capsule's
          // opener only opens children of its current list (another turn's
          // child would open the whole list instead).
          if (!widget.active && widget.subagents.isNotEmpty)
            TurnSubagentCards(
              subagents: [for (final a in widget.subagents) scope.current(a)],
              clock: scope.clock,
              ticking: false,
            ),
          if (widget.active && status.tasks != null)
            TurnTasksLive(tasks: status.tasks!),
          if (!widget.active &&
              ownedTasks != null &&
              ownedTasks.isNotEmpty) ...[
            TurnFoldLine(
              key: const ValueKey('thinking-trace-tasks'),
              label: turnTasksFoldLabel(s, ownedTasks.asHistory),
              leading: HIcons.checklist_rounded,
              expanded: _tasksExpanded,
              onTap: () => setState(() => _tasksExpanded = !_tasksExpanded),
            ),
            TurnInlineDisclosure(
              open: _tasksExpanded,
              child: TurnTasksHistory(tasks: ownedTasks.asHistory),
            ),
          ],
          if (widget.active &&
              scope.approvalChoice != null &&
              scope.approvalTool != null)
            Text(
              '${scope.approvalChoice == 'deny' ? s.adkDenied : s.adkAllowed} · ${approvalDisplayText(scope.approvalTool, s)}',
              key: const ValueKey('approval-transcript-line'),
            ),
        ],
      );
      return headerBuilder(
        context,
        TurnInlineActivity(
          label: shownLabel,
          spokenLabel: label,
          shortLabel: compactLabel == label ? null : compactLabel,
          startedAt:
              status.startedAt ??
              _turnEvents.firstOrNull?.startedAt ??
              (_pillStart ??= scope.clock()),
          clock: scope.clock,
          live: widget.active,
          failed: outcomeIcon != null || entries.any((entry) => entry.failed),
          glyph: liveGlyph,
          steps: tools.length,
          open: _inlineOpen,
          onTap: () => setState(() => _inlineOpen = !_inlineOpen),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // The delegated children and the task list live in the capsule
            // above the composer; the children also get their T3 cards
            // below the live block (L9).
            // The approved live look: while the turn runs and the list is
            // closed, the last actions, the thought and the plan are there
            // without a tap; opening the card shows the whole list instead.
            // L9 (T3): the turn's last thought as T3 folds it, one grey line
            // that opens on a tap. The opened list keeps its own thoughts.
            if (widget.active && !_inlineOpen)
              if (_lastThought case final thought?)
                TurnThoughtRow(
                  id: thought.id,
                  text: thought.preview,
                  running: !thought.isDone && !thought.isFailed,
                ),
            if (widget.active && !_inlineOpen)
              ..._liveBlock(
                context,
                tools: [
                  for (final entry in tools)
                    if (!isAgentTaskToolLabel(entry.toolName ?? '')) entry,
                ],
                tasks: null,
              ),
            TurnInlineDisclosure(open: _inlineOpen, child: details),
            // L9 (T3): each delegated child of the live turn as its card
            // under the live line. The capsule above the composer stays.
            if (widget.active && status.subagents.isNotEmpty)
              TurnSubagentCards(
                subagents: status.subagents,
                clock: scope.clock,
                onOpen: scope.onOpenSubagent,
              ),
            ...running,
            for (final entry in entries) ?entry.attachment,
          ],
        ),
      );
    }
    final reduceMotion = HermesMotion.reduced(context);
    Widget folding(Widget? body) {
      final box = SizedBox(width: double.infinity, child: body);
      return reduceMotion
          ? box
          : AnimatedSize(
              duration: HermesMotion.base,
              curve: Curves.easeOut,
              alignment: AlignmentDirectional.topStart,
              child: box,
            );
    }

    final liveTasks = widget.active
        ? (scope != null ? scope.status.tasks : _ownedTasks)
        : null;
    final history = widget.active ? null : ownedTasks?.asHistory;
    // Under the name: while it runs, an activity word and the clock; when it
    // ends, «Trabajó X», which folds the steps. The pills above the composer
    // ([liveInPill]) keep telling the live state themselves.
    Widget pill = const SizedBox.shrink(
      key: ValueKey('turn-step-cards-no-status'),
    );
    var foldable = false;
    // A run of steps is its own line, which says «Pensando» or «Trabajó» and
    // folds the steps; the pills only speak while there is no step yet.
    final hasStepLine = entries.any(
      (entry) => entry.isToolStep || entry.kind == TurnStepCardKind.thought,
    );
    if (!widget.liveInPill && !hasStepLine) {
      if (widget.active) {
        final started =
            scope?.status.startedAt ??
            source
                .map((event) => event.startedAt)
                .whereType<DateTime>()
                .fold<DateTime?>(
                  null,
                  (first, at) =>
                      first == null || at.isBefore(first) ? at : first,
                ) ??
            (_pillStart ??= (scope?.clock ?? DateTime.now)());
        pill = TurnActivityPill(
          key: const ValueKey('turn-activity-pill'),
          startedAt: started,
          clock: scope?.clock,
        );
      } else if (_foldLabel(s).lead case final worked?) {
        foldable = true;
        pill = TurnWorkedPill(
          key: const ValueKey('turn-worked-pill'),
          label: worked,
          open: _workedOpen,
          onTap: () => setState(() => _workedOpen = !_workedOpen),
        );
      }
    }
    final details = Column(
      key: ValueKey(
        widget.active ? 'thinking-trace-live' : 'thinking-trace-settled',
      ),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        TurnStepCards(
          key: _stepCardsKey,
          entries: entries,
          animateInitial: widget.active,
          live: widget.active && !widget.liveInPill,
          duration: widget.duration,
        ),
        ...running,
        if (liveTasks != null && liveTasks.isNotEmpty)
          TurnTasksLive(tasks: liveTasks),
        if (history != null && history.isNotEmpty) ...[
          TurnFoldLine(
            key: const ValueKey('thinking-trace-tasks'),
            label: turnTasksFoldLabel(s, history),
            leading: HIcons.checklist_rounded,
            expanded: _tasksExpanded,
            onTap: () {
              HermesHaptics.selection();
              setState(() => _tasksExpanded = !_tasksExpanded);
            },
          ),
          folding(_tasksExpanded ? TurnTasksHistory(tasks: history) : null),
        ],
      ],
    );
    return headerBuilder(
      context,
      pill,
      foldable ? folding(_workedOpen ? details : null) : details,
    );
  }

  /// The newest thought of the turn with words in it, for the T3 row.
  ChatTraceEvent? get _lastThought {
    for (final event in _turnEvents.reversed) {
      if (event.kind == ChatTraceEventKind.reasoning &&
          event.preview.trim().isNotEmpty) {
        return event;
      }
    }
    return null;
  }

  /// A memory write as a step of the live window: its state is read there
  /// from [TurnStepCardEntry.memory] and `running`/`failed`.
  TurnStepCardEntry _liveMemoryEntry(
    ChatTraceEvent event,
    DateTime Function()? clock,
  ) {
    final s = Strings.of(context);
    final step = _turnStep(event);
    return TurnStepCardEntry(
      id: event.id,
      kind: TurnStepCardKind.tool,
      title: activityStepTitle(s, step),
      detail: event.memory?.preview,
      running: !event.isDone && !event.isFailed,
      failed: event.isFailed,
      startedAt: step.startedAt,
      clock: clock,
      toolName: event.label,
      memory: event.memory,
      semanticsLabel: activityStepTitle(s, step),
    );
  }

  /// The live turn's block under its card (mock `turno3.html`): the window
  /// of at most four actions with its connector, and the plan. The thought
  /// stays in its closed row (vivo-1458: always closed, as T3).
  List<Widget> _liveBlock(
    BuildContext context, {
    required List<TurnStepCardEntry> tools,
    required AgentTaskList? tasks,
  }) {
    return [
      if (tools.isNotEmpty) LiveTurnWindow(steps: tools),
      if (tasks != null && tasks.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: HermesSpace.x2),
          child: TurnTasksLive(tasks: tasks),
        ),
    ];
  }

  /// «Trabajó 1:12 · 3 comandos»: how the turn ended and what it used,
  /// counted by kind in Desktop's order (`run-summary.ts`). Skills go by
  /// their name. Mock 138 v2: a turn that used tools says how long it
  /// worked, in bold; one that only thought keeps Desktop's «Pensó durante
  /// 9s», and a stopped, failed or recovered turn its outcome.
  ({String? lead, String label}) _foldLabel(Strings s) {
    final parts = toolRunSummaryParts(
      s,
      summarizeToolRun(
        _settledToolSteps
            .where((event) => !isAgentTaskToolLabel(event.label))
            .map(_summaryStep),
      ),
    );
    final duration = measuredActivityDuration(widget.duration);
    final worked =
        parts.isNotEmpty &&
        duration != null &&
        duration >= const Duration(seconds: 1) &&
        (_outcome == TraceOutcome.completed ||
            _outcome == TraceOutcome.working);
    if (worked) {
      return (
        lead: s.tk140WorkedFor(thinkingTime(s, duration)),
        label: parts.join(' · '),
      );
    }
    return (
      lead: null,
      label: [_cleanTraceStatus(_summary), ...parts].join(' · '),
    );
  }

  /// The opened turn, oldest first: each thought as a quoted block, each
  /// tool as a row with what it left to review.
  List<Widget> _openSteps(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final events = _turnEvents;
    final hidden = events.length > _openStepRows
        ? events.length - _openStepRows
        : 0;
    return [
      if (hidden > 0)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Text(
            s.liveOlderSteps(hidden),
            style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
          ),
        ),
      for (final event in events.skip(hidden))
        if (event.kind == ChatTraceEventKind.reasoning) ...[
          // Mock 137 A: a finished thought is its line, «Pensamiento ·
          // 12 s». Closed as T3 draws it until the line is tapped
          // (thread-work-log.tsx:1041-1316; ronda 1 tramo 2; vivo-1458:
          // always, no setting).
          if (event.preview.trim().isNotEmpty)
            ThinkingLine(
              key: ValueKey('thinking-trace-step-${event.id}'),
              text: event.preview,
              duration: event.duration,
            ),
        ] else
          ..._toolRows(event, outputs: true),
      Semantics(
        button: true,
        label: s.chatCopyTrace,
        onTap: _copyTrace,
        child: ExcludeSemantics(
          child: TextButton.icon(
            key: const ValueKey('thinking-trace-copy'),
            onPressed: _copyTrace,
            style: TextButton.styleFrom(
              foregroundColor: colors.textTertiary,
              minimumSize: const Size(48, 48),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              textStyle: const TextStyle(fontSize: 10.5),
              shape: const StadiumBorder(),
              overlayColor: colors.textSecondary.withValues(alpha: 0.12),
            ),
            icon: const Icon(HIcons.content_copy, size: 12),
            label: Text(s.chatCopyTrace),
          ),
        ),
      ),
    ];
  }

  /// Once the turn ends: at most two quiet lines above the reply, each a
  /// button that opens what it names. Nothing is left that looks alive.
  Widget _buildSettledTurn(
    BuildContext context,
    Widget Function(BuildContext context, Widget summary, Widget details)
    headerBuilder,
    AgentTaskList? ownedTasks,
  ) {
    final s = Strings.of(context);
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final hasSteps = _turnEvents.isNotEmpty;
    final tasks = ownedTasks?.asHistory;
    final fold = _foldLabel(s);
    // What a line opens keeps the full width whether open or closed, so
    // only its height animates: it unfolds downwards from its line instead
    // of growing out of the middle of the row.
    Widget folding(Widget? body) {
      final box = SizedBox(width: double.infinity, child: body);
      return reduceMotion
          ? box
          : AnimatedSize(
              duration: HermesMotion.base,
              curve: Curves.easeOut,
              alignment: AlignmentDirectional.topStart,
              child: box,
            );
    }

    return headerBuilder(
      context,
      TurnFoldLine(
        key: const ValueKey('thinking-trace-summary'),
        lead: fold.lead,
        label: fold.label,
        leading: fold.lead == null ? null : HIcons.done_rounded,
        expanded: _expanded,
        onTap: hasSteps
            ? () {
                HermesHaptics.selection();
                setState(() => _userExpanded = !_expanded);
              }
            : null,
      ),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          folding(
            hasSteps && _expanded
                ? Column(
                    key: const ValueKey('thinking-trace-steps'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: _openSteps(context),
                  )
                : null,
          ),
          // mp1215: a landed memory write stays visible, folded or not.
          memorySavedMarkers(
            _landedMemory,
            padding: const EdgeInsets.only(top: 2),
          ),
          if (tasks != null && tasks.isNotEmpty) ...[
            TurnFoldLine(
              key: const ValueKey('thinking-trace-tasks'),
              label: turnTasksFoldLabel(s, tasks),
              leading: HIcons.checklist_rounded,
              expanded: _tasksExpanded,
              onTap: () {
                HermesHaptics.selection();
                setState(() => _tasksExpanded = !_tasksExpanded);
              },
            ),
            folding(_tasksExpanded ? TurnTasksHistory(tasks: tasks) : null),
          ],
        ],
      ),
    );
  }

  Widget _buildTraceDetails(
    HermesThemeColors colors,
    AgentTaskList? tasks, {
    bool muted = false,
  }) {
    final s = Strings.of(context);
    final now = DateTime.now();
    final steps = _visibleEvents.reversed
        .map(
          (event) => ActivityStep(
            id: event.id,
            kind: switch (event.kind) {
              ChatTraceEventKind.reasoning => ActivityStepKind.reasoning,
              ChatTraceEventKind.skill => ActivityStepKind.skill,
              ChatTraceEventKind.tool => ActivityStepKind.tool,
            },
            label: event.label,
            status: event.isFailed
                ? ActivityStepStatus.failed
                : event.isDone
                ? ActivityStepStatus.done
                : ActivityStepStatus.running,
            detail: event.detail,
            startedAt: event.startedAt,
            duration: event.duration,
            text: event.preview.trim().isEmpty ? null : event.preview.trim(),
            title: event.title,
          ),
        )
        .toList(growable: false);
    final outputs = <String, ToolOutputRecord>{
      for (final event in _visibleEvents)
        if (event.output != null) event.id: event.output!,
    };
    return Padding(
      padding: EdgeInsets.only(left: muted ? 50 : 40, top: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (tasks != null)
            ActivityTasksSection(
              tasks: tasks,
              dense: true,
              incomplete: !widget.active && tasks.hasOpen,
            ),
          if (steps.isNotEmpty)
            ActivityDoneSection(
              steps: steps,
              now: now,
              dense: true,
              muted: muted,
              trailingFor: outputs.isEmpty
                  ? null
                  : (step) {
                      final card = toolOutputCard(outputs[step.id]);
                      return card == null
                          ? null
                          : Padding(
                              padding: const EdgeInsets.only(
                                left: 20,
                                top: 2,
                                bottom: 4,
                              ),
                              child: card,
                            );
                    },
              rowAttachments: widget.rowAttachments,
            ),
          const SizedBox(height: 6),
          Semantics(
            button: true,
            label: s.chatCopyTrace,
            onTap: _copyTrace,
            child: ExcludeSemantics(
              child: TextButton.icon(
                key: const ValueKey('thinking-trace-copy'),
                onPressed: _copyTrace,
                style: TextButton.styleFrom(
                  foregroundColor: colors.textTertiary,
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  textStyle: const TextStyle(fontSize: 10.5),
                  shape: const StadiumBorder(),
                  overlayColor: colors.textSecondary.withValues(alpha: 0.12),
                ),
                icon: const Icon(HIcons.content_copy, size: 12),
                label: Text(s.chatCopyTrace),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    // Una traza solo de herramientas puente no tiene nada que desplegar.
    final hasEvents = widget.active
        ? widget.events.isNotEmpty
        : _visibleEvents.isNotEmpty;
    final tasks = widget.events.isNotEmpty ? _ownedTasks : null;
    final indicator = _indicatorSpec(colors);

    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    final headerBuilder = widget.headerBuilder;
    if (headerBuilder != null && widget.stepCards) {
      return _buildStepCardsTurn(context, headerBuilder, tasks);
    }
    if (headerBuilder != null) {
      return widget.active
          ? _buildLiveTurn(context, headerBuilder)
          : _buildSettledTurn(context, headerBuilder, tasks);
    }
    // El estado vivo lo cuenta la pastilla de actividad, no la burbuja.
    if (widget.active && widget.liveInPill) {
      return const SizedBox.shrink(
        key: ValueKey('thinking-trace-live-in-pill'),
      );
    }

    if (widget.active && !hasEvents) {
      return Padding(
        padding: const EdgeInsets.only(left: 12, right: 16, top: 3, bottom: 1),
        child: Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380, minHeight: 48),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _TraceStateIcon(
                  icon: indicator.icon,
                  color: indicator.color,
                  animate: indicator.animate,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: HermesShimmerText(
                    _cleanTraceStatus(widget.headline),
                    key: const ValueKey('thinking-shimmer'),
                    style: TextStyle(
                      color: indicator.color,
                      fontSize: ThinkingTraceCard.statusFontSize,
                      fontWeight: FontWeight.w700,
                      letterSpacing: ThinkingTraceCard.statusLetterSpacing,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(left: 12, right: 16, top: 8, bottom: 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: hasEvents
                    ? () {
                        HermesHaptics.selection();
                        setState(() => _userExpanded = !_expanded);
                      }
                    : null,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    children: [
                      _TraceStateIcon(
                        icon: indicator.icon,
                        color: indicator.color,
                        animate: indicator.animate,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: widget.active
                            ? HermesShimmerText(
                                _cleanTraceStatus(_summary),
                                key: ValueKey<String>(
                                  'trace-current-${_cleanTraceStatus(_summary)}',
                                ),
                                style: TextStyle(
                                  color: indicator.color,
                                  fontSize: ThinkingTraceCard.statusFontSize,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing:
                                      ThinkingTraceCard.statusLetterSpacing,
                                ),
                              )
                            : _TraceStatusWord(
                                label: _summary,
                                color: indicator.color,
                                reduceMotion: reduceMotion,
                              ),
                      ),
                      if (hasEvents) ...[
                        if (tasks != null) ...[
                          const SizedBox(width: 8),
                          AgentTaskChip(tasks: tasks),
                        ],
                        const SizedBox(width: 8),
                        AnimatedRotation(
                          turns: _expanded ? 0.5 : 0,
                          duration: reduceMotion
                              ? Duration.zero
                              : const Duration(milliseconds: 160),
                          child: Icon(
                            HIcons.expand_more,
                            size: 18,
                            color: colors.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              memorySavedMarkers(
                _landedMemory,
                padding: const EdgeInsets.only(left: 25),
              ),
              if (hasEvents)
                if (reduceMotion)
                  _expanded
                      ? _buildTraceDetails(colors, tasks)
                      : const SizedBox.shrink()
                else
                  AnimatedSize(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOut,
                    child: _expanded
                        ? _buildTraceDetails(colors, tasks)
                        : const SizedBox.shrink(),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

class _IconAction extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback onTap;

  const _IconAction({
    required this.icon,
    required this.color,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(icon, size: 14, color: color),
        ),
      ),
    );
  }
}
