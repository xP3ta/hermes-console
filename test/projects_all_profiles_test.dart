// The all-bots project tree (F2 of the 1.5.0 plan): one read of
// `GET /api/profiles/projects/tree`, or, when a grant scoped to one bot
// refuses it, one read per bot merged as Hermes Desktop merges them
// (`apps/desktop/electron/profile-session-routing.test.ts`, "all-profiles
// project tree merges one read per profile by folder"), plus the
// `projects.changed` signal.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/project_tree_all.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/projects_all_profiles.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';

Map<String, dynamic> _session(String id, String profile, num last) => {
  'id': id,
  'profile': profile,
  'last_active': last,
};

/// Desktop's own fixture, profile by profile.
Map<String, Map<String, dynamic>> _pages() => {
  'default': {
    'projects': [
      {
        'id': 'auto:/repo',
        'mergeKey': '/repo',
        'path': '/repo',
        'label': 'repo',
        'isAuto': true,
        'sessionCount': 2,
        'totalTokens': 10,
        'totalCostUsd': 1,
        'lastActive': 5,
        'previewSessions': [
          _session('d1', 'default', 5),
          _session('d2', 'default', 1),
        ],
        'repos': [
          {
            'id': 'r',
            'sessionCount': 2,
            'groups': [
              {
                'id': 'main',
                'sessionCount': 2,
                'sessions': [_session('d1', 'default', 5)],
              },
            ],
          },
        ],
      },
      {
        'id': '__no_project__',
        'mergeKey': '__no_project__',
        'isNoProject': true,
        'sessionCount': 1,
        'lastActive': 2,
        'previewSessions': [_session('d3', 'default', 2)],
      },
    ],
    'active_id': null,
    'scoped_session_ids': ['d1'],
    'errors': <Object>[],
  },
  'work': {
    'projects': [
      {
        'id': 'p_abc',
        'mergeKey': '/repo',
        'path': '/repo',
        'label': 'Declared',
        'isAuto': false,
        'sessionCount': 1,
        'totalTokens': 5,
        'totalCostUsd': 0.5,
        'lastActive': 9,
        'previewSessions': [_session('w1', 'work', 9)],
        'repos': [
          {
            'id': 'r',
            'sessionCount': 1,
            'groups': [
              {
                'id': 'main',
                'sessionCount': 1,
                'sessions': [_session('w1', 'work', 9)],
              },
            ],
          },
        ],
      },
    ],
    'active_id': null,
    'scoped_session_ids': ['w1'],
    'errors': <Object>[],
  },
};

void main() {
  test('one read when the grant covers every bot', () async {
    final asked = <String>[];
    final reader = ProjectsAllProfilesReader(
      get: (endpoint) async {
        asked.add(endpoint);
        return {
          'projects': [
            {
              'id': 'p_abc',
              'mergeKey': '/repo',
              'path': '/repo',
              'label': 'Declared',
              'previewSessions': [
                _session('w1', 'work', 9),
                _session('d1', 'default', 5),
              ],
            },
          ],
          'active_id': null,
          'scoped_session_ids': ['w1', 'd1'],
          'errors': [
            {'profile': 'broken', 'error': 'database is locked'},
          ],
        };
      },
      profileNames: () async => fail('no per-bot read needed'),
    );

    final tree = await reader.read(previewLimit: 3);

    expect(asked, ['profiles/projects/tree?preview_limit=3']);
    expect(tree.assembledPerProfile, isFalse);
    expect(tree.projects.single.mergeKey, '/repo');
    expect(tree.projects.single.profiles, ['work', 'default']);
    expect(
      tree.projects.single.node.previewSessions.map((s) => s.profile),
      ['work', 'default'],
    );
    expect(tree.scopedSessionIds, ['w1', 'd1']);
    // The server's text never leaves the parser.
    expect(tree.errors, [
      const ProjectTreeProfileError(profile: 'broken', reason: 'error'),
    ]);
  });

  test('a grant scoped to one bot (403): one read per bot, merged by '
      'mergeKey as Desktop does', () async {
    final asked = <String>[];
    final pages = _pages();
    final reader = ProjectsAllProfilesReader(
      get: (endpoint) async {
        asked.add(endpoint);
        final query = Uri.parse('x:/$endpoint').queryParameters;
        final profile = query['profile'];
        if (profile == null || profile == 'broken') {
          throw const DashboardHttpException(403, body: 'profile_scope_mismatch');
        }
        return jsonDecode(jsonEncode(pages[profile])) as Map<String, dynamic>;
      },
      profileNames: () async => ['default', 'work', 'broken', 'work'],
    );

    final tree = await reader.read(previewLimit: 2);

    expect(asked.first, 'profiles/projects/tree?preview_limit=2');
    expect(asked.skip(1).toList()..sort(), [
      'profiles/projects/tree?preview_limit=2&profile=broken',
      'profiles/projects/tree?preview_limit=2&profile=default',
      'profiles/projects/tree?preview_limit=2&profile=work',
    ]);
    expect(tree.assembledPerProfile, isTrue);
    expect(tree.projects.map((p) => p.node.label.isEmpty ? p.node.id : p.node.label), [
      'Declared',
      '__no_project__',
    ]);
    final repo = tree.projects.first;
    expect(repo.mergeKey, '/repo');
    expect(repo.node.automatic, isFalse, reason: 'declared beats auto');
    expect(repo.node.sessionCount, 3);
    expect(repo.node.lastActive, 9);
    expect(repo.node.previewSessions.map((s) => s.id), ['w1', 'd1']);
    expect(repo.node.repositories.single.sessionCount, 3);
    expect(
      repo.node.repositories.single.lanes.single.sessions.map((s) => s.id),
      ['w1', 'd1'],
    );
    expect(repo.profiles, ['work', 'default']);
    expect(tree.scopedSessionIds, ['d1', 'w1']);
    expect(tree.errors, [
      const ProjectTreeProfileError(profile: 'broken', reason: 'forbidden'),
    ]);
  });

  test('the raw merge keeps Desktop totals', () {
    final pages = _pages();
    final merged = mergeProfileProjectTrees([
      ProfileTreeRead.data('default', pages['default']!),
      ProfileTreeRead.data('work', pages['work']!),
      ProfileTreeRead.failed('broken', 'forbidden'),
    ], 2);
    final repo = (merged['projects'] as List).first as Map<String, dynamic>;
    expect(repo['totalTokens'], 15);
    expect(repo['totalCostUsd'], 1.5);
    expect(merged['active_id'], isNull);
    expect(merged['errors'], [
      {'profile': 'broken', 'error': 'forbidden'},
    ]);
    // The inputs are not mutated.
    expect(
      ((pages['work']!['projects'] as List).first as Map)['sessionCount'],
      1,
    );
  });

  test('no bot readable: the read fails, naming each bot', () async {
    final reader = ProjectsAllProfilesReader(
      get: (_) async => throw const DashboardHttpException(403),
      profileNames: () async => ['default'],
    );
    await expectLater(
      reader.read(),
      throwsA(
        isA<ProjectsAllProfilesUnavailable>().having(
          (e) => e.errors,
          'errors',
          [const ProjectTreeProfileError(profile: 'default', reason: 'forbidden')],
        ),
      ),
    );
  });

  test('an older Hermes without the route is unsupported, not empty', () async {
    final reader = ProjectsAllProfilesReader(
      get: (_) async => throw const DashboardHttpException(404),
      profileNames: () async => fail('no per-bot read for a missing route'),
    );
    await expectLater(
      reader.read(),
      throwsA(isA<ProjectsAllProfilesUnsupported>()),
    );
  });

  test('perProfile skips the refused single read', () async {
    final asked = <String>[];
    final reader = ProjectsAllProfilesReader(
      get: (endpoint) async {
        asked.add(endpoint);
        return _pages()['work']!;
      },
      profileNames: () async => ['work'],
    );
    final tree = await reader.read(perProfile: true);
    expect(asked, ['profiles/projects/tree?preview_limit=3&profile=work']);
    expect(tree.projects.single.node.label, 'Declared');
  });

  test('projects.changed is a re-read signal; other events are not', () async {
    final source = StreamController<TuiGatewayEvent>();
    source
      ..add(
        const TuiGatewayEvent(
          type: 'projects.changed',
          sessionId: '',
          payload: {},
        ),
      )
      ..add(
        const TuiGatewayEvent(type: 'groups.changed', sessionId: '', payload: {}),
      );
    unawaited(source.close());
    final seen = await projectsChanges(source.stream).toList();
    expect(seen, hasLength(1));
  });
}
