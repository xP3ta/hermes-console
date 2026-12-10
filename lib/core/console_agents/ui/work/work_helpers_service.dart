// Which service a tool step used (mock f2: «Leída la issue #41 · GitHub»),
// read only from what the step itself says: a tool of an MCP server named as
// a known service (`mcp__github__get_issue`, Hermes' `mcp_sentry_…`), or a
// command whose program is that service's own CLI (`gh`, `glab`,
// `sentry-cli`…). A step that says neither gets no mark: nothing is guessed.
library;

import '../../../models/activity_snapshot.dart';
import '../../../widgets/link_brand_icon.dart' show serviceBrandSlug;

/// The service a step used: [slug] for its bundled mark, [label] as written.
typedef WorkStepService = ({String slug, String label});

/// How each service with a bundled mark is written.
const Map<String, String> _labels = {
  'asana': 'Asana',
  'atlassian': 'Atlassian',
  'bitbucket': 'Bitbucket',
  'circleci': 'CircleCI',
  'cloudflare': 'Cloudflare',
  'codecov': 'Codecov',
  'confluence': 'Confluence',
  'datadog': 'Datadog',
  'digitalocean': 'DigitalOcean',
  'discord': 'Discord',
  'dropbox': 'Dropbox',
  'figma': 'Figma',
  'firebase': 'Firebase',
  'github': 'GitHub',
  'gitlab': 'GitLab',
  'gmail': 'Gmail',
  'googledocs': 'Google Docs',
  'googledrive': 'Google Drive',
  'googlemaps': 'Google Maps',
  'grafana': 'Grafana',
  'huggingface': 'Hugging Face',
  'jira': 'Jira',
  'linear': 'Linear',
  'miro': 'Miro',
  'mongodb': 'MongoDB',
  'netlify': 'Netlify',
  'notion': 'Notion',
  'paypal': 'PayPal',
  'postman': 'Postman',
  'sentry': 'Sentry',
  'shopify': 'Shopify',
  'snyk': 'Snyk',
  'stripe': 'Stripe',
  'supabase': 'Supabase',
  'telegram': 'Telegram',
  'trello': 'Trello',
  'vercel': 'Vercel',
  'webflow': 'Webflow',
  'wordpress': 'WordPress',
  'youtube': 'YouTube',
  'zoom': 'Zoom',
};

/// The services' own command-line programs.
const Map<String, String> _programs = {
  'gh': 'github',
  'glab': 'gitlab',
  'sentry-cli': 'sentry',
  'vercel': 'vercel',
  'netlify': 'netlify',
  'supabase': 'supabase',
  'stripe': 'stripe',
  'firebase': 'firebase',
  'wrangler': 'cloudflare',
  'doctl': 'digitalocean',
  'snyk': 'snyk',
  'codecov': 'codecov',
  'linear': 'linear',
  'huggingface-cli': 'huggingface',
};

/// Tool names that run a command, whose detail is the command line.
const Set<String> _commandTools = {
  'terminal',
  'bash',
  'shell',
  'execute',
  'command',
  'exec_command',
  'run_command',
};

WorkStepService _service(String slug) =>
    (slug: slug, label: _labels[slug] ?? slug);

/// The service of an MCP tool name, or null.
WorkStepService? workMcpService(String tool) {
  final name = tool.trim().toLowerCase();
  // Claude Code and Codex: `mcp__<server>__<tool>`.
  final pair = RegExp(r'^mcp__(.+?)__').firstMatch(name);
  if (pair != null) {
    final slug = serviceBrandSlug(pair.group(1)!);
    return slug == null ? null : _service(slug);
  }
  // Hermes: `mcp_<server>_<tool>`; the server may itself hold `_`, so the
  // longest leading part that names a service wins.
  if (!name.startsWith('mcp_')) return null;
  final parts = name.substring(4).split('_');
  for (var end = parts.length - 1; end >= 1; end--) {
    final slug = serviceBrandSlug(parts.sublist(0, end).join('_'));
    if (slug != null) return _service(slug);
  }
  return null;
}

/// The service whose own CLI a command line runs, or null.
WorkStepService? workCommandService(String command) {
  for (final part in command.split(RegExp(r'&&|\|\||[;|]'))) {
    final words = part.trim().split(RegExp(r'\s+'));
    var i = 0;
    // `FOO=bar gh …`, `sudo gh …`, `npx vercel …`.
    while (i < words.length &&
        (words[i].contains('=') ||
            words[i] == 'sudo' ||
            words[i] == 'npx' ||
            words[i] == 'env')) {
      i++;
    }
    if (i >= words.length) continue;
    final program = words[i].split('/').last.toLowerCase();
    final slug = _programs[program];
    if (slug != null && i + 1 < words.length) return _service(slug);
  }
  return null;
}

/// The service a tool step used, from its own name and command only.
WorkStepService? workStepService(ActivityStep step) {
  if (step.kind != ActivityStepKind.tool) return null;
  final mcp = workMcpService(step.label);
  if (mcp != null) return mcp;
  final tool = step.label.trim().toLowerCase();
  final command = step.commandLine;
  if (command != null) return workCommandService(command);
  final detail = step.detail;
  if (detail != null && _commandTools.contains(tool)) {
    return workCommandService(detail);
  }
  // A nameless tool is labelled by its detail (the command itself).
  if (detail == null && step.label.contains(' ')) {
    return workCommandService(step.label);
  }
  return null;
}
