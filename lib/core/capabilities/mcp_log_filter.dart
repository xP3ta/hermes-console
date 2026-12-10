// Splits the shared MCP stderr log (`mcp-stderr.log`) into the part that
// belongs to one server. Every stdio subprocess writes a banner when it
// starts; the lines after it belong to that server until the next banner.
//
// Same marker as Hermes Desktop's `filterStdioSections`: the current banner
// is `<asctime> ===== starting …`, the older one `===== [<time>] starting …`.
final RegExp _stdioMarker = RegExp(
  r"^(?:\d{4}-\d{2}-\d{2} [\d:,]+ )?===== (?:\[.*\] )?starting MCP server '(.+)' =====$",
);

List<String> filterStdioSections(List<String> lines, String server) {
  final out = <String>[];
  var inSection = false;
  for (final line in lines) {
    final marker = _stdioMarker.firstMatch(line);
    if (marker != null) inSection = marker.group(1) == server;
    if (inSection) out.add(line);
  }
  return out;
}

/// One line of a server log as the log view draws it: the line with its
/// credentials already hidden, split at what the server itself wrote.
final class McpLogLine {
  /// `hh:mm:ss` from the line's own timestamp; empty when the line has none
  /// (no time is ever made up).
  final String time;

  /// `YYYY-MM-DD` of that timestamp; empty when the line has none.
  final String date;

  /// The logging level the server wrote (`INFO`, `ERROR`…); empty when the
  /// line carries none (a stdio server's own stderr never does).
  final String level;

  /// What is left of the line after its timestamp (and an `INFO` / `DEBUG`
  /// level, which says nothing); `WARNING` and `ERROR` stay in the text, so
  /// the colour is never the only sign.
  final String text;

  const McpLogLine({
    required this.text,
    this.time = '',
    this.date = '',
    this.level = '',
  });

  /// Marked as an error by the server's logging level (ERROR or CRITICAL),
  /// never guessed from the words of the line.
  bool get isError => level == 'ERROR' || level == 'CRITICAL';
}

/// Hermes' log format (`hermes_logging.py` `_LOG_FORMAT`, and the stderr
/// relay of stdio servers): `%(asctime)s` first, then the level when the
/// logging module wrote the line.
final RegExp _stamp = RegExp(
  r'^(\d{4}-\d{2}-\d{2}) (\d{2}:\d{2}:\d{2})(?:,\d{1,6})? ',
);
final RegExp _level = RegExp(r'^(DEBUG|INFO|WARNING|ERROR|CRITICAL)\b ?');

/// Splits each line (after [mask], which runs on the WHOLE raw line first,
/// so nothing unmasked is ever cut out of it). A line with no timestamp of
/// its own continues the record above it (a traceback, a wrapped message):
/// it takes that record's level, never its time.
List<McpLogLine> parseMcpLogLines(
  List<String> lines, {
  required String Function(String) mask,
}) {
  final out = <McpLogLine>[];
  var carried = '';
  for (final raw in lines) {
    final line = mask(raw);
    final stamp = _stamp.firstMatch(line);
    if (stamp == null) {
      out.add(McpLogLine(text: line, level: carried));
      continue;
    }
    var rest = line.substring(stamp.end);
    final level = _level.firstMatch(rest);
    final name = level?.group(1) ?? '';
    if (name == 'INFO' || name == 'DEBUG') rest = rest.substring(level!.end);
    carried = name;
    out.add(
      McpLogLine(
        text: rest,
        time: stamp.group(2)!,
        date: stamp.group(1)!,
        level: name,
      ),
    );
  }
  return out;
}
