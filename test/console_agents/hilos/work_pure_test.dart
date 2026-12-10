// The pure rules of Hilos: the terminal's first line, where a pasted link
// came from, the title of an unnamed thread, the threads a bot could only
// propose (§10.12) and the needs as notices.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_client.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_new_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_panes.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart';
import 'package:hermes_android/core/console_agents/work_notices.dart';
import 'package:hermes_android/core/console_agents/work_proposals.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/link_brand_glyphs.dart';
import 'package:hermes_android/core/widgets/link_brand_icon.dart';

import '../support/fake_console_agents_server.dart';

final _now = DateTime.utc(2026, 11, 27, 12);
double _secondsAgo(int seconds) => _now.millisecondsSinceEpoch / 1000 - seconds;

Map<String, dynamic> _fallback([Map<String, dynamic>? proposal]) {
  final fixture =
      FakeConsoleAgentsServer.fixtures['tool.work_create']!['fallback']
          as Map<String, dynamic>;
  final copy = FakeConsoleAgentsServer.copy(fixture);
  if (proposal != null) {
    (copy['proposal'] as Map<String, dynamic>).addAll(proposal);
  }
  return copy;
}

Map<String, dynamic> _user(String text) => {'role': 'user', 'content': text};

Map<String, dynamic> _call(
  String id, {
  String name = 'work_create',
  Object? arguments,
}) => {
  'role': 'assistant',
  'content': '',
  'tool_calls': [
    {
      'id': id,
      'type': 'function',
      'function': {'name': name, 'arguments': jsonEncode(arguments ?? {})},
    },
  ],
};

Map<String, dynamic> _answer(String id, Object result, {int age = 5}) => {
  'role': 'tool',
  'tool_call_id': id,
  'content': jsonEncode(result),
  'timestamp': _secondsAgo(age),
};

List<WorkDraft> _drafts(List<Map<String, dynamic>> rows) => workProposalDrafts(
  rows,
  chatSession: 'chat-1',
  profile: 'research',
  now: _now,
);

void main() {
  group('service marks', () {
    test('only a service of that exact name has a bundled mark', () {
      expect(serviceBrandSlug('google_drive'), 'googledrive');
      expect(serviceBrandSlug('Sentry'), 'sentry');
      // No mark is bundled, or the name is too plain to mean the brand.
      expect(serviceBrandSlug('airtable'), isNull);
      expect(serviceBrandSlug('go'), isNull);
      expect(serviceBrandSlug('x'), isNull);
      expect(serviceBrandSlug('mi-servidor'), isNull);
      for (final slug in serviceBrandSlugs) {
        expect(linkBrandGlyphPaths, contains(slug), reason: slug);
      }
    });

    // Family I: a service without a mark shows a neutral glyph, not
    // initials (the owner: no letters standing in for a brand).
    testWidgets('a known service shows its mark, another a neutral glyph', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.hermesRedDark,
          home: const Row(
            children: [
              ServiceMark(slug: 'notion', label: 'Notion'),
              ServiceMark(slug: 'airtable', label: 'Airtable'),
            ],
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('service-brand-notion')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('service-neutral-airtable')),
        findsOneWidget,
      );
      expect(find.text('A'), findsNothing);
    });
  });

  group('terminal', () {
    test('enters the folder, quoted, then runs the command', () {
      expect(workTerminalLine("/srv/it's here"), startsWith('cd -- '));
      expect(workTerminalLine("/srv/it's here"), contains(r"'\''"));
      expect(
        workTerminalLine('/srv/app', 'codex login'),
        endsWith('&& codex login'),
      );
    });

    test('refuses an empty folder or one with control characters', () {
      expect(workTerminalLine(''), isNull);
      expect(workTerminalLine('/srv/a\nrm -rf /'), isNull);
      expect(workTerminalLine('/srv/a\u007f'), isNull);
    });
  });

  group('pasted link', () {
    test('GitHub issues and pull requests, GitLab merge requests', () {
      final issue = workOriginFromLink('https://github.com/o/r/issues/12')!;
      expect((issue.kind, issue.ref), ('issue', '#12'));
      final pr = workOriginFromLink('https://github.com/o/r/pull/7')!;
      expect((pr.kind, pr.ref), ('issue', '#7'));
      final mr = workOriginFromLink(
        'https://gitlab.com/g/r/-/merge_requests/3',
      )!;
      expect((mr.kind, mr.ref), ('issue', '#3'));
    });

    test('Sentry and Linear keep their reference', () {
      final sentry = workOriginFromLink('https://acme.sentry.io/issues/4512/')!;
      expect((sentry.kind, sentry.ref), ('sentry', '4512'));
      final linear = workOriginFromLink(
        'https://linear.app/acme/issue/ENG-42/title',
      )!;
      expect((linear.kind, linear.ref), ('linear', 'ENG-42'));
    });

    test('another address is only a link; not a link is nothing', () {
      expect(workOriginFromLink('https://example.org/x')!.ref, isNull);
      expect(workOriginFromLink('ENG-42'), isNull);
      expect(workOriginFromLink('ssh://host/x'), isNull);
    });
  });

  test('an unnamed thread takes the first line, cut at 80', () {
    expect(
      workTitleFromBrief('  Arregla el login\nDetalles'),
      'Arregla el login',
    );
    final long = workTitleFromBrief('a' * 200);
    expect(long.runes.length, 80);
    expect(long, endsWith('…'));
  });

  group('a bot could only propose the thread (§10.12)', () {
    test('the result of work_create becomes one create call', () {
      final draft = _drafts([
        _user('Exporta los pedidos'),
        _call('call_1'),
        _answer('call_1', _fallback()),
      ]).single;
      expect(draft.title, 'Exportar pedidos a Excel');
      expect(draft.clientRequestId, 'call_1');
      expect(draft.createdByToolCall, 'call_1');
      expect(draft.createdByProfile, 'research');
      expect(draft.createdBySession, 'chat-1');
      expect(draft.origin!.kind, 'chat');
      expect(draft.origin!.session, 'chat-1');
      expect(draft.permissions, AgentPermissions.edits);
      // The server's own default: a copy when there is git.
      expect(draft.worktreeMode, isNull);
      expect(draft.confirmFull, isFalse);
      expect(draft.agents!.single.agent, 'claude');
    });

    test('the tool_call bridge counts when it runs work_create alone', () {
      final rows = [
        _user('x'),
        _call(
          'call_b',
          name: 'tool_call',
          arguments: {
            'calls': [
              {'name': 'work_create', 'arguments': {}},
            ],
          },
        ),
        _answer('call_b', _fallback()),
      ];
      expect(_drafts(rows).single.clientRequestId, 'call_b');
    });

    test('text of any other tool never starts a thread', () {
      expect(
        _drafts([
          _user('lee la web'),
          _call('call_2', name: 'web_extract'),
          _answer('call_2', _fallback()),
        ]),
        isEmpty,
      );
      // A tool row whose call is unknown counts for nothing either.
      expect(_drafts([_user('x'), _answer('call_9', _fallback())]), isEmpty);
    });

    test('only the turn that just ended, and not old rows', () {
      expect(
        _drafts([
          _user('antes'),
          _call('call_old'),
          _answer('call_old', _fallback()),
          _user('ahora'),
        ]),
        isEmpty,
      );
      expect(
        _drafts([
          _user('x'),
          _call('call_stale'),
          _answer('call_stale', _fallback(), age: 13 * 3600),
        ]),
        isEmpty,
      );
    });

    test('a materialized or refused result creates nothing', () {
      expect(
        _drafts([
          _user('x'),
          _call('a'),
          _answer('a', {'ok': true, 'materialized': true, 'work': 'wrk_1'}),
          _call('b'),
          _answer('b', {'ok': false, 'error': 'no'}),
        ]),
        isEmpty,
      );
    });

    test('a repeated row counts once', () {
      expect(
        _drafts([
          _user('x'),
          _call('c'),
          _answer('c', _fallback()),
          _answer('c', _fallback()),
        ]),
        hasLength(1),
      );
    });

    test('never full permissions; an issue keeps its kind', () {
      final draft = _drafts([
        _user('x'),
        _call('d'),
        _answer(
          'd',
          _fallback({
            'permissions': 'full',
            'worktree': false,
            'source': {
              'kind': 'issue',
              'url': 'https://github.com/o/r/issues/1',
              'ref': '#1',
            },
          }),
        ),
      ]).single;
      expect(draft.permissions, isNull);
      expect(draft.worktreeMode, 'none');
      expect(draft.origin!.kind, 'issue');
      expect(draft.origin!.ref, '#1');
      expect(draft.toJson()['confirm_full'], isNot(true));
    });

    test('a long tool call id is sent hashed in both places', () {
      final id = 'call_${'x' * 90}';
      final draft = _drafts([
        _user('x'),
        _call(id),
        _answer(id, _fallback()),
      ]).single;
      final hashed = sha256.convert(utf8.encode(id)).toString();
      expect(draft.clientRequestId, hashed);
      expect(draft.createdByToolCall, hashed);
      expect(hashed.length, 64);
    });
  });

  test('needs become notices with the agent names', () {
    final needs = WorkNeeds.fromJson(
      FakeConsoleAgentsServer.resultOf('needs.list'),
    );
    final notices = workNeedNotices(needs, (id) => id.toUpperCase());
    // One notice per need, helpers' cards included (§10.17).
    expect(notices, hasLength(needs.needs.length));
    expect(notices.take(3).map((n) => n.kind), [
      'approval',
      'proposal',
      'signed_out',
    ]);
    expect(notices.first.who, 'CLAUDE');
    expect(notices.first.since, 1795800125);
    expect(notices.first.objectId, notices.first.workId);
  });
}
