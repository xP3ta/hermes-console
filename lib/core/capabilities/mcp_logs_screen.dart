// On-demand log view of one MCP server. One read when it opens and one per
// manual refresh or source switch; there is no timer, and the lines live in
// this State only (never persisted, never exported).
//
// Each line shows the time it carries (`hh:mm:ss` of Hermes' own timestamp;
// a line without one is shown without a time). «Errores» keeps the lines
// whose logging level is ERROR or CRITICAL: the level the server wrote, not
// a guess from the words. A stdio server's own stderr has no level, so that
// source has no «Errores» chip.
import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../design/hermes_design.dart';
import '../theme/app_theme.dart';
import '../console_agents/ui/work/work_chrome.dart';
import '../widgets/hermes_premium_ui.dart' show HermesSegment;
import 'capabilities_repository.dart';
import 'capability_ui.dart';
import 'mcp_log_filter.dart';
import 'spp_safety.dart';

enum _LogSource { server, agent }

enum _LogFilter { all, errors }

class McpLogsScreen extends StatefulWidget {
  final CapabilitiesRepository repository;
  final String server;

  /// stdio servers have their own stderr log; others only show up in the
  /// agent log.
  final bool stdio;

  const McpLogsScreen({
    super.key,
    required this.repository,
    required this.server,
    required this.stdio,
  });

  @override
  State<McpLogsScreen> createState() => _McpLogsScreenState();
}

class _McpLogsScreenState extends State<McpLogsScreen> {
  late _LogSource _source = widget.stdio ? _LogSource.server : _LogSource.agent;
  List<McpLogLine>? _lines;
  _LogFilter _filter = _LogFilter.all;
  Object? _error;
  bool _loading = true;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final lines = await widget.repository.mcpLogLines(
        widget.server,
        stdio: _source == _LogSource.server,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        // The server's log may name a credential: hidden before anything
        // else reads the line.
        _lines = parseMcpLogLines(lines, mask: sppMaskLogLine);
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _lines = null;
        _error = error;
        _loading = false;
      });
      // A server without the route has nothing to show: leave the screen so
      // the detail can hide its entry.
      if (capabilityFailureKindOf(error) == CapabilityFailureKind.unsupported) {
        Navigator.of(context).maybePop();
      }
    }
  }

  void _select(_LogSource source) {
    if (source == _source) return;
    _source = source;
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final lines = _lines;
    // Only a log whose lines carry a level can be filtered by it.
    final levelled = lines != null && lines.any((l) => l.level.isNotEmpty);
    final filter = levelled ? _filter : _LogFilter.all;
    final shown = lines == null
        ? null
        : filter == _LogFilter.errors
        ? [
            for (final line in lines)
              if (line.isError) line,
          ]
        : lines;
    return WorkSubpage(
      listKey: const ValueKey('cph-logs-list'),
      title: '${s.conDetLogsTitle} · ${widget.server}',
      actions: [
        IconButton(
          key: const ValueKey('cph-logs-refresh'),
          tooltip: s.cphLogsRefresh,
          icon: const Icon(HIcons.refresh_rounded),
          onPressed: _loading ? null : _load,
        ),
      ],
      children: [
        if (widget.stdio) ...[
          WorkSegmented<_LogSource>(
            value: _source,
            onChanged: _select,
            segments: [
              HermesSegment(
                key: const ValueKey('cph-logs-seg-server'),
                value: _LogSource.server,
                label: s.cphLogsSourceServer,
              ),
              HermesSegment(
                key: const ValueKey('cph-logs-seg-agent'),
                value: _LogSource.agent,
                label: s.cphLogsSourceAgent,
              ),
            ],
          ),
          const SizedBox(height: HermesPaneScale.gap),
        ],
        if (!_loading && _error == null && levelled) ...[
          WorkChips<_LogFilter>(
            selected: filter,
            onSelected: (value) => setState(() => _filter = value),
            chips: [
              WorkChip(
                key: const ValueKey('cph-logs-filter-all'),
                value: _LogFilter.all,
                label: s.conDetLogsAll,
              ),
              WorkChip(
                key: const ValueKey('cph-logs-filter-errors'),
                value: _LogFilter.errors,
                label: s.conDetLogsErrors,
              ),
            ],
          ),
          const SizedBox(height: HermesSpace.x2),
        ],
        if (_loading)
          const WorkLoading(key: ValueKey('cph-logs-busy'))
        else if (_error != null)
          WorkErrorLine(
            key: const ValueKey('cph-logs-error'),
            message: capabilityFailureMessage(s, _error!),
            retryLabel: s.commonRetry,
            onRetry: _load,
          )
        else if (lines == null || lines.isEmpty)
          WorkEmpty(
            key: const ValueKey('cph-logs-empty'),
            icon: HIcons.receipt_long_outlined,
            title: s.cphLogsEmpty,
          )
        else if (shown!.isEmpty)
          WorkEmpty(
            key: const ValueKey('cph-logs-no-errors'),
            icon: HIcons.check_circle_outline_rounded,
            title: s.conDetLogsNoErrors,
          )
        else ...[
          if (!lines.any((l) => l.time.isNotEmpty))
            Padding(
              key: const ValueKey('cph-logs-no-time'),
              padding: const EdgeInsets.only(bottom: HermesSpace.x2),
              child: Text(
                s.conDetLogsNoTime,
                style: HermesType.support.copyWith(
                  color: Theme.of(context).hermes.textSecondary,
                ),
              ),
            ),
          _LogText(lines: shown),
        ],
      ],
    );
  }
}

/// The lines as one selectable text, one line per entry: the time in the
/// secondary colour, then the line; ERROR / CRITICAL lines in the theme's
/// error colour. A day is named only when the lines span more than one.
class _LogText extends StatelessWidget {
  const _LogText({required this.lines});

  final List<McpLogLine> lines;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final days = {
      for (final line in lines)
        if (line.date.isNotEmpty) line.date,
    };
    final spans = <TextSpan>[];
    var day = '';
    for (final line in lines) {
      if (spans.isNotEmpty) spans.add(const TextSpan(text: '\n'));
      if (days.length > 1 && line.date.isNotEmpty && line.date != day) {
        day = line.date;
        spans.add(
          TextSpan(
            text: '$day\n',
            style: TextStyle(color: colors.textSecondary),
          ),
        );
      }
      if (line.time.isNotEmpty) {
        spans.add(
          TextSpan(
            text: '${line.time}  ',
            style: TextStyle(color: colors.textSecondary),
          ),
        );
      }
      spans.add(
        TextSpan(
          text: line.text,
          style: line.isError ? TextStyle(color: colors.error) : null,
        ),
      );
    }
    return SelectableText.rich(
      TextSpan(children: spans),
      key: const ValueKey('cph-logs-text'),
      style: HermesType.mono.copyWith(
        color: colors.textPrimary,
        fontSize: HermesType.valueSize,
        height: 1.5,
      ),
    );
  }
}
