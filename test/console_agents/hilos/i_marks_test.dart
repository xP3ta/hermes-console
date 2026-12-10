// Family I: official marks stand bare (no tile, fill or border of Console's
// own behind them), an agent or service without a mark wears a neutral glyph
// and never initials. The thread header's profile faces left (owner, 30
// nov).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/connector_logo.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/profile_identity.dart';
import 'package:hermes_android/core/services/bot_roster_store.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/work_provider_logos.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'i_support.dart';
import '../support/fake_console_agents_server.dart';

/// Anything that paints a fill or a border behind [of]'s glyph.
Finder _plates(Finder of) => find.descendant(
  of: of,
  matching: find.byWidgetPredicate(
    (w) =>
        w is DecoratedBox ||
        w is ColoredBox ||
        w is Material ||
        w is PhysicalModel ||
        (w is Container && (w.decoration != null || w.color != null)),
  ),
);

Widget _host(List<Widget> children, {ThemeData? theme}) => MaterialApp(
  theme: theme ?? AppTheme.hermesRedDark,
  home: Scaffold(body: Wrap(children: children)),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ProfileIdentities.instance.reset();
    BotRosterRegistry.shared.forget('c1');
  });
  tearDown(() {
    ProfileIdentities.instance.reset();
    BotRosterRegistry.shared.forget('c1');
    WorkFeed.disposeShared();
  });

  group('agent marks', () {
    for (final theme in [AppTheme.hermesRedDark, AppTheme.hermesRedLight]) {
      testWidgets('bare, no plate behind any glyph '
          '(${theme.brightness.name})', (tester) async {
        await tester.pumpWidget(
          _host(theme: theme, [
            for (final (id, label, mark, _) in iCatalog)
              AgentMark(agent: id, label: label, mark: mark, size: 32),
          ]),
        );
        for (final (id, _, _, _) in iCatalog) {
          final mark = find.byWidgetPredicate(
            (w) => w is AgentMark && w.agent == id,
          );
          expect(_plates(mark), findsNothing, reason: id);
          // Never letters standing in for a brand.
          expect(
            find.descendant(of: mark, matching: find.byType(Text)),
            findsNothing,
            reason: id,
          );
          // Every mark takes the same square.
          expect(tester.getSize(mark), const Size(32, 32), reason: id);
        }
      });
    }

    testWidgets('the official mark, the maker\'s, else the neutral glyph', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host([
          for (final (id, label, mark, _) in iCatalog)
            AgentMark(agent: id, label: label, mark: mark),
          const AgentMark(agent: 'amp', label: 'Amp'),
        ]),
      );
      for (final id in [
        'claude',
        'codex',
        'opencode',
        'gemini',
        'qwen',
        'copilot',
        'cline',
        // Kimi Code: Moonshot AI's mark (provenance in ASSET_PROVENANCE.md).
        'kimi',
      ]) {
        expect(find.byKey(ValueKey('agent-mark-$id')), findsOneWidget);
      }
      // Ronda 1: Antigravity has its official mark (T3's PNG).
      final agy = find.byKey(const ValueKey('agent-mark-agy'));
      expect(agy, findsOneWidget);
      final image = tester.widget<Image>(
        find.descendant(of: agy, matching: find.byType(Image)),
      );
      expect((image.image as AssetImage).assetName, antigravityMarkAsset);
      expect(File(antigravityMarkAsset).existsSync(), isTrue);
      expect(
        File('pubspec.yaml').readAsStringSync(),
        contains('- $antigravityMarkAsset'),
      );
      for (final id in ['amp']) {
        final neutral = find.byKey(ValueKey('agent-neutral-$id'));
        expect(neutral, findsOneWidget, reason: id);
        expect(
          find.descendant(of: neutral, matching: find.byType(Icon)),
          findsOneWidget,
        );
      }
      expect(find.text('KC'), findsNothing);
      expect(find.text('A'), findsNothing);
      // Screen readers still hear the agent's name.
      expect(find.bySemanticsLabel('Antigravity'), findsOneWidget);
    });

    // Ronda 150 (owner): a thread run by Pi (`agent='pi'`, no mark file, as
    // the plugin stores it) showed the neutral terminal glyph. Pi's mark is
    // the one the work pill already ships (work_provider_logos.dart, T3
    // Tools, MIT): bare, at the one scale, in its own inks.
    for (final theme in [AppTheme.hermesRedDark, AppTheme.hermesRedLight]) {
      testWidgets('Pi wears the mark the app ships for it, not the neutral '
          'glyph (${theme.brightness.name})', (tester) async {
        await tester.pumpWidget(
          _host(theme: theme, [
            const AgentMark(agent: 'pi', label: 'pi', size: 32),
          ]),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('agent-neutral-pi')), findsNothing);
        final mark = find.byKey(const ValueKey('agent-mark-pi'));
        expect(mark, findsOneWidget);
        expect(
          find.descendant(of: mark, matching: find.byType(Icon)),
          findsNothing,
        );
        final paint = tester.widget<CustomPaint>(
          find.descendant(of: mark, matching: find.byType(CustomPaint)),
        );
        final painter = paint.painter;
        expect(painter, isA<WorkLogoPainter>());
        painter as WorkLogoPainter;
        expect(painter.logo, same(workProviderLogos[WorkProvider.pi]));
        expect(painter.dark, theme.brightness == Brightness.dark);
        // Bare, at the one scale every mark takes.
        expect(_plates(mark), findsNothing);
        expect(tester.getSize(mark), const Size(32, 32));
        expect(paint.size, const Size.square(32 * workMarkGlyphScale));
        expect(find.bySemanticsLabel('pi'), findsOneWidget);
      });
    }

    testWidgets('a monochrome mark takes the theme\'s ink', (tester) async {
      for (final theme in [AppTheme.hermesRedDark, AppTheme.hermesRedLight]) {
        await tester.pumpWidget(
          _host(theme: theme, [
            const AgentMark(agent: 'amp', label: 'Amp'),
          ]),
        );
        // MaterialApp animates from one theme to the next.
        await tester.pumpAndSettle();
        final icon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const ValueKey('agent-neutral-amp')),
            matching: find.byType(Icon),
          ),
        );
        expect(icon.color, theme.hermes.textSecondary);
      }
    });
  });

  group('connector and service marks', () {
    testWidgets('bare, and a neutral glyph without a mark', (tester) async {
      await tester.pumpWidget(
        _host([
          const ConnectorLogo(name: 'github', title: 'GitHub'),
          const ConnectorLogo(name: 'mi-servidor', title: 'Mi servidor'),
          const ServiceMark(slug: 'notion', label: 'Notion'),
          const ServiceMark(slug: 'airtable', label: 'Airtable'),
        ]),
      );
      for (final type in [ConnectorLogo, ServiceMark]) {
        expect(_plates(find.byType(type)), findsNothing, reason: '$type');
        expect(
          find.descendant(of: find.byType(type), matching: find.byType(Text)),
          findsNothing,
          reason: '$type',
        );
      }
      expect(
        find.byKey(const ValueKey('connector-brand-github')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('connector-neutral')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('service-neutral-airtable')),
        findsOneWidget,
      );
      // The logo keeps its square: the rows do not move.
      expect(
        tester.getSize(find.byType(ConnectorLogo).first),
        const Size(36, 36),
      );
    });
  });

  test('fixture sanity: the running thread is led by a bot', () {
    final work =
        FakeConsoleAgentsServer.resultOf('work.get')['work']
            as Map<String, dynamic>;
    expect((work['created_by'] as Map)['kind'], 'bot');
  });
}
