// The name an agent's thread goes by. The service leaves `title` empty, or
// repeats the agent's name, until someone renames it, which made every thread
// of one agent look the same: then the first thing asked names it, else its
// folder.
library;

/// [title] when it says something of its own, else the first line of
/// [firstMessage], else «folder · agent», else the agent.
String agentThreadTitle({
  required String title,
  required String agentName,
  required String cwd,
  String? firstMessage,
}) {
  final own = title.trim();
  if (own.isNotEmpty && own.toLowerCase() != agentName.trim().toLowerCase()) {
    return own;
  }
  final asked = _firstLine(firstMessage ?? '');
  if (asked.isNotEmpty) return asked;
  final folder = cwd.split('/').where((part) => part.isNotEmpty).lastOrNull;
  if (folder == null) return agentName;
  return agentName.isEmpty ? folder : '$folder · $agentName';
}

String _firstLine(String text) {
  for (final line in text.split('\n')) {
    final value = line.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (value.isEmpty) continue;
    final runes = value.runes;
    return runes.length <= 80
        ? value
        : '${String.fromCharCodes(runes.take(79)).trimRight()}…';
  }
  return '';
}
