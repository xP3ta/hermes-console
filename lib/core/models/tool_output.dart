/// Displayable output of a finished tool call — a file edit's diff or a
/// terminal's captured output — keyed by the gateway's stable tool id.
///
/// Sources (Desktop parity, `lib/chat-messages/tool-parts.ts`):
/// - live `tool.complete` (`inline_diff`, parsed `result`), recorded by the
///   chat's [ToolOutputLedger];
/// - durable tool rows (`tool_call_id`, raw `content`), where `patch`
///   results still carry their own `diff`.
/// Nothing is fetched: a record only exists when the server sent the data.
library;

import 'dart:collection';
import 'dart:convert';

import '../utils/ansi_text.dart';
import '../utils/unified_diff.dart';

/// Desktop `tool-render-class.ts` `FILE_EDIT_TOOL_NAMES`.
const Set<String> fileEditToolNames = {'edit_file', 'patch', 'write_file'};

/// Desktop `fallback-model` `rendersAnsi`.
const Set<String> terminalOutputToolNames = {'terminal', 'execute_code'};

/// Tool names whose result carries structured web search entries.
const Set<String> webSearchToolNames = {'web_search'};

bool isFileEditToolName(String name) => fileEditToolNames.contains(name);

bool isWebSearchToolName(String name) => webSearchToolNames.contains(name);

/// One hit from a `web_search` tool result (`data.web[]`).
final class WebSearchResult {
  const WebSearchResult({
    required this.title,
    required this.url,
    this.description = '',
    this.position,
  });

  final String title;
  final String url;
  final String description;
  final int? position;

  @override
  bool operator ==(Object other) =>
      other is WebSearchResult &&
      other.title == title &&
      other.url == url &&
      other.description == description &&
      other.position == position;

  @override
  int get hashCode => Object.hash(title, url, description, position);
}

const int _maxDiffChars = 200 * 1024;
const int _maxOutputChars = 64 * 1024;

final RegExp _hunkHeader = RegExp(r'^@@', multiLine: true);

final class ToolOutputRecord {
  final String toolId;
  final String name;

  /// Per-file diffs of a landed edit (empty when the server sent none).
  final List<FileDiff> files;

  /// Terminal/execute_code output, ANSI SGR kept for colouring.
  final String? output;
  final int? exitCode;

  /// Structured hits returned by a `web_search` call.
  final List<WebSearchResult> searchResults;

  const ToolOutputRecord({
    required this.toolId,
    required this.name,
    this.files = const [],
    this.output,
    this.exitCode,
    this.searchResults = const [],
  });

  bool get hasDiff => files.isNotEmpty;
  bool get hasOutput => output != null && output!.trim().isNotEmpty;
  bool get hasSearchResults => searchResults.isNotEmpty;

  /// Live `tool.complete` payload.
  static ToolOutputRecord? fromCompletePayload(Map<String, dynamic> payload) {
    final explicitName = _string(payload['name']);
    final fallbackName = explicitName == null
        ? _string(payload['tool_name']) ?? _string(payload['tool'])
        : null;
    final name =
        explicitName ??
        (fallbackName != null && isWebSearchToolName(fallbackName)
            ? fallbackName
            : null);
    if (name == null) return null;
    final id =
        _string(payload['tool_id']) ??
        (isWebSearchToolName(name)
            ? _string(payload['tool_call_id']) ??
                  _string(payload['call_id']) ??
                  _string(payload['id'])
            : null);
    if (id == null) return null;
    if (payload['error'] != null || payload['status'] == 'error') {
      return null;
    }
    final args = _map(payload['args']);
    final result = _decode(payload['result']);
    return _build(
      id: id,
      name: name,
      args: args,
      result: result,
      inlineDiff: _string(payload['inline_diff']),
    );
  }

  /// Durable tool row (`role: tool`) coalesced under an assistant turn.
  static ToolOutputRecord? fromToolRow(Map<String, dynamic> row) {
    final id = _string(row['tool_call_id']);
    final name = _string(row['tool_name']) ?? _string(row['name']);
    if (id == null || name == null) return null;
    final rawResult = isWebSearchToolName(name)
        ? _untrustedPayload(row['content'] ?? row['result'] ?? row['output'])
        : row['content'];
    return _build(
      id: id,
      name: name,
      args: const {},
      result: _decode(rawResult),
      inlineDiff: _storedInlineDiff(row['display_metadata']),
    );
  }

  static ToolOutputRecord? _build({
    required String id,
    required String name,
    required Map<String, dynamic> args,
    required Object? result,
    String? inlineDiff,
  }) {
    final record = result is Map<String, dynamic>
        ? result
        : const <String, dynamic>{};
    if (isFileEditToolName(name)) {
      if (record['success'] == false || record['error'] is String) return null;
      final raw =
          inlineDiff ??
          _string(record['inline_diff']) ??
          _string(record['diff']);
      if (raw == null || raw.length > _maxDiffChars) return null;
      final cleaned = cleanInlineDiff(raw);
      if (cleaned.isEmpty) return null;
      final path =
          _string(args['path']) ??
          _string(args['file']) ??
          _string(args['filepath']) ??
          _string(record['path']) ??
          _string(record['resolved_path']) ??
          '';
      // A section with no change and no hunk (stray chrome) would fold
      // into an empty «+00 −00» card: only real edits get one.
      final files = splitFileDiffs(cleaned, fallbackPath: path)
          .where((f) => !f.stats.isEmpty || _hunkHeader.hasMatch(f.diff))
          .toList(growable: false);
      if (files.isEmpty) return null;
      return ToolOutputRecord(toolId: id, name: name, files: files);
    }
    if (terminalOutputToolNames.contains(name)) {
      String? output;
      int? exit;
      if (record.isNotEmpty) {
        final parts = [
          _string(record['output']) ?? _string(record['stdout']),
          _string(record['stderr']),
        ].whereType<String>().where((p) => p.trim().isNotEmpty);
        output = parts.isEmpty ? null : parts.join('\n');
        final code = record['exit_code'] ?? record['returncode'];
        exit = code is int ? code : (code is num ? code.toInt() : null);
      } else if (result is String && result.trim().isNotEmpty) {
        output = result;
      }
      if (output == null || output.trim().isEmpty) return null;
      if (output.length > _maxOutputChars) {
        output = output.substring(output.length - _maxOutputChars);
      }
      return ToolOutputRecord(
        toolId: id,
        name: name,
        output: sanitizeAnsiForRender(output).trimRight(),
        exitCode: exit,
      );
    }
    if (isWebSearchToolName(name)) {
      if (record['success'] == false || record['error'] is String) return null;
      final hits = _parseWebSearchResults(record);
      if (hits.isEmpty) return null;
      return ToolOutputRecord(
        toolId: id,
        name: name,
        searchResults: List<WebSearchResult>.unmodifiable(hits),
      );
    }
    return null;
  }
}

/// Bounded per-chat store of live tool outputs (newest wins, oldest evicted).
final class ToolOutputLedger {
  ToolOutputLedger({this.capacity = 256});

  final int capacity;
  final LinkedHashMap<String, ToolOutputRecord> _records = LinkedHashMap();
  int _revision = 0;

  int get revision => _revision;

  ToolOutputRecord? operator [](String id) => _records[id];

  /// Records a `tool.complete`; false when it carries nothing to show.
  bool recordComplete(Map<String, dynamic> payload) {
    final record = ToolOutputRecord.fromCompletePayload(payload);
    if (record == null) return false;
    put(record);
    return true;
  }

  void put(ToolOutputRecord record) {
    _records.remove(record.toolId);
    _records[record.toolId] = record;
    while (_records.length > capacity) {
      _records.remove(_records.keys.first);
    }
    _revision++;
  }

  void clear() {
    if (_records.isEmpty) return;
    _records.clear();
    _revision++;
  }
}

/// Index of durable tool outputs from internal transcript rows (assistant
/// rows carry their coalesced results under [toolResultsKey]).
Map<String, ToolOutputRecord> indexDurableToolOutputs(
  Iterable<Map<String, dynamic>> rows, {
  required String toolResultsKey,
}) {
  final index = <String, ToolOutputRecord>{};
  final callNames = <String, String>{};
  void collectCallNames(Map<String, dynamic> row) {
    final calls = row['tool_calls'];
    if (calls is List) {
      for (final raw in calls) {
        if (raw is! Map) continue;
        final id = _string(raw['id']) ?? _string(raw['tool_call_id']);
        final fn = raw['function'];
        final name =
            _string(fn is Map ? fn['name'] : null) ??
            _string(raw['name']) ??
            _string(raw['tool_name']);
        if (id != null && name != null) callNames[id] = name;
      }
    }
    final trace = row['_activity_trace'];
    if (trace is List) {
      for (final raw in trace) {
        if (raw is! Map || raw['kind'] != 'tool') continue;
        final id = _string(raw['id']);
        final label = _string(raw['label']);
        if (id != null && label != null) {
          callNames.putIfAbsent(id, () => label);
        }
      }
    }
  }

  void absorb(Object? raw) {
    if (raw is! Map) return;
    final row = Map<String, dynamic>.from(raw);
    final id = _string(row['tool_call_id']);
    final explicitName = _string(row['tool_name']) ?? _string(row['name']);
    final inferredName = explicitName == null && id != null
        ? callNames[id]
        : null;
    final name =
        explicitName ??
        (inferredName != null && isWebSearchToolName(inferredName)
            ? inferredName
            : '');
    if (!isFileEditToolName(name) &&
        !terminalOutputToolNames.contains(name) &&
        !isWebSearchToolName(name)) {
      return;
    }
    final normalized = explicitName != null
        ? row
        : <String, dynamic>{...row, 'tool_name': name};
    final record = ToolOutputRecord.fromToolRow(normalized);
    if (record != null) index[record.toolId] = record;
  }

  for (final row in rows) {
    if (row['role'] == 'assistant') collectCallNames(row);
  }
  for (final row in rows) {
    final role = row['role'];
    if (role == 'tool') {
      absorb(row);
    } else if (role == 'assistant') {
      final results = row[toolResultsKey];
      if (results is List) results.forEach(absorb);
    }
  }
  return index;
}

List<WebSearchResult> _parseWebSearchResults(Map<String, dynamic> record) {
  final data = _map(record['data']);
  final rawList =
      data['web'] ??
      record['web'] ??
      data['news'] ??
      data['results'] ??
      record['results'];
  if (rawList is! List || rawList.isEmpty) return const [];
  final hits = <WebSearchResult>[];
  for (final raw in rawList) {
    if (raw is! Map) continue;
    final url = _httpUrl(raw['url']);
    if (url == null) continue;
    final title = _string(raw['title'])?.trim() ?? '';
    final description =
        _string(raw['description'])?.trim() ??
        _string(raw['snippet'])?.trim() ??
        '';
    final rawPosition = raw['position'];
    final position = rawPosition is int
        ? rawPosition
        : (rawPosition is num ? rawPosition.toInt() : null);
    hits.add(
      WebSearchResult(
        title: title,
        url: url,
        description: description,
        position: position,
      ),
    );
  }
  return hits;
}

String? _httpUrl(Object? value) {
  final raw = _string(value)?.trim();
  if (raw == null) return null;
  final uri = Uri.tryParse(raw);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  if ((scheme != 'http' && scheme != 'https') || uri.host.isEmpty) return null;
  return raw;
}

String? _string(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : value;
}

Map<String, dynamic> _map(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return Map<String, dynamic>.from(value);
  if (value is String && value.trimLeft().startsWith('{')) {
    final decoded = _decode(value);
    if (decoded is Map<String, dynamic>) return decoded;
  }
  return const {};
}

final RegExp _untrustedOpen = RegExp(r'^\s*<untrusted_tool_result\b[^>]*>');
const String _untrustedClose = '</untrusted_tool_result>';

/// A durable `web_search` row as the agent stores it: `<untrusted_tool_result
/// …>`, a notice, a blank line, the result, then the closing tag (the same
/// reading as `chat_content_extractor`). Anything else is returned as is.
Object? _untrustedPayload(Object? value) {
  if (value is! String) return value;
  final open = _untrustedOpen.firstMatch(value);
  if (open == null) return value;
  final close = value.lastIndexOf(_untrustedClose);
  if (close <= open.end) return value;
  final wrapped = value.substring(open.end, close).trim();
  final start = wrapped.indexOf('\n\n');
  return start == -1 ? wrapped : wrapped.substring(start + 2);
}

Object? _decode(Object? value) {
  if (value is Map) return Map<String, dynamic>.from(value);
  if (value is! String) return value;
  final trimmed = value.trimLeft();
  if (!trimmed.startsWith('{')) return value;
  try {
    final decoded = jsonDecode(trimmed);
    return decoded is Map ? Map<String, dynamic>.from(decoded) : value;
  } catch (_) {
    // A result with trailing text (`{…}\n\n[Tool loop warning…]`) or
    // truncated JSON is still plain output.
    return value;
  }
}

String? _storedInlineDiff(Object? displayMetadata) {
  final display = _map(displayMetadata);
  final metadata = _map(display['tool_result_metadata']);
  return _string(metadata['inline_diff']);
}
