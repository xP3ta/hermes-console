import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/interactive_prompt.dart';
import 'package:hermes_android/core/services/approval_response.dart';
import 'package:hermes_android/core/services/interactive_prompt_reducer.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_plain_links.dart';
import 'package:hermes_android/core/widgets/chat_approval_dock.dart';
import 'package:hermes_android/core/widgets/interactive_prompt_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

Widget _host(Widget child) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromMode(AppThemeMode.dark),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

List<String> _clipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return copied;
}

void main() {
  test('only the schemes of the chat, without the punctuation around', () {
    expect(
      plainLinkUrls([
        'Ver https://example.com/a_(b). (http://example.org/x), '
            '<https://example.net/?q=1&r=2>。 mailto:a@example.com!',
      ]),
      [
        'https://example.com/a_(b)',
        'http://example.org/x',
        'https://example.net/?q=1&r=2',
        'mailto:a@example.com',
      ],
    );
    expect(
      plainLinkUrls([
        'file:///etc/passwd intent://x tel:123 javascript:alert(1) '
            'ssh://host https:// https://cut.example/pa… '
            'https://user:pw@example.com/ www.example.com',
      ]),
      isEmpty,
    );
  });

  testWidgets('a link of an approval opens or copies and never answers it', (
    tester,
  ) async {
    final copied = _clipboard(tester);
    final answers = <String>[];
    await tester.pumpWidget(
      _host(
        ChatApprovalDock(
          approval: const {
            'request_id': 'a',
            'tool': 'terminal',
            'description': 'See https://docs.example.com/risk',
            'command': 'notify mailto:ops@example.com',
            'choices': ['once', 'deny'],
          },
          onChoice: (submission) async {
            answers.add(submission.choice);
            return ApprovalSendResult.accepted;
          },
        ),
      ),
    );
    await tester.tapOnText(
      find.textRange.ofSubstring('mailto:ops@example.com'),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('approval-view-full')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    for (final url in [
      'mailto:ops@example.com',
      'https://docs.example.com/risk',
    ]) {
      await tester.tap(find.byKey(ValueKey('plain-link-copy-$url')));
      await tester.pump();
    }
    expect(copied, ['mailto:ops@example.com', 'https://docs.example.com/risk']);
    expect(answers, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('links of a question and its choices copy without answering', (
    tester,
  ) async {
    final copied = _clipboard(tester);
    final answers = <String>[];
    final key = InteractivePromptKey(runtimeSessionId: 'r', requestId: 'q');
    final request = ClarifyPromptRequest(
      key: key,
      question: 'Abro https://example.com/plan?',
      choices: const ['Usar https://example.com/other', 'No'],
    );
    await tester.pumpWidget(
      _host(
        InteractivePromptCard(
          entry: InteractivePromptEntry(
            key: key,
            request: request,
            status: InteractivePromptStatus.pending,
          ),
          busy: false,
          onSubmit: answers.add,
          onCancel: () {},
        ),
      ),
    );
    for (final url in [
      'https://example.com/plan',
      'https://example.com/other',
    ]) {
      expect(find.byKey(ValueKey('plain-link-open-$url')), findsOneWidget);
      await tester.ensureVisible(find.byKey(ValueKey('plain-link-copy-$url')));
      await tester.tap(find.byKey(ValueKey('plain-link-copy-$url')));
      await tester.pump();
    }
    expect(copied, ['https://example.com/plan', 'https://example.com/other']);
    expect(answers, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}
