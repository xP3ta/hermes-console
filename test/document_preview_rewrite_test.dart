// PERF-06 follow-up: the in-memory digest memo of document previews must not
// serve the picture of old bytes after the file is rewritten at the same path.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/artifact_viewer/web_preview.dart';
import 'package:hermes_android/core/widgets/chat/embeds/document_previews.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'support/fake_webview_platform.dart';

const _svgA =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">'
    '<rect width="4" height="4"/></svg>';
const _svgB =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20">'
    '<circle cx="10" cy="10" r="8" fill="red"/></svg>';

Widget _host(File file) => MaterialApp(
  theme: AppTheme.fromId('dark'),
  locale: const Locale('en'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: 360,
        child: DocumentFilePreview.svg(
          key: UniqueKey(),
          file: file,
          name: 'diagram.svg',
          onOpen: () {},
        ),
      ),
    ),
  ),
);

void main() {
  late Directory directory;

  setUp(() {
    WebViewPlatform.instance = FakeWebViewPlatform();
    directory = Directory.systemTemp.createTempSync('doc-preview-rewrite-');
  });

  tearDown(() {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });

  testWidgets('an SVG rewritten at the same path is not shown from the old '
      'digest', (tester) async {
    final file = File('${directory.path}/diagram.svg');
    await tester.runAsync(() => file.writeAsString(_svgA));

    await tester.pumpWidget(_host(file));
    final first = tester.widget<InlineWebPreview>(
      find.byType(InlineWebPreview),
    );
    final keyA = await tester.runAsync(() => first.resolveSnapshotKey!());
    expect(keyA, isNotNull, reason: 'precondition: version A was hashed');
    // Let the first preview's own lookup finish on version A.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpWidget(const SizedBox.shrink());

    // Same path, other bytes (and another size).
    await tester.runAsync(() => file.writeAsString(_svgB));
    await tester.pumpWidget(_host(file));
    final mounted = tester.state(find.byType(InlineWebPreview));
    expect(
      tester
          .widget<InlineWebPreview>(find.byType(InlineWebPreview))
          .knownSnapshotKey!(),
      keyA,
      reason: 'precondition: the memo still names version A at mount',
    );
    // Let the off-thread stat of the new preview land.
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }

    // The preview that started from version A's picture is replaced by one
    // that does not: a kept picture of A would otherwise stay on screen.
    expect(
      identical(tester.state(find.byType(InlineWebPreview)), mounted),
      isFalse,
    );
    final second = tester.widget<InlineWebPreview>(
      find.byType(InlineWebPreview),
    );
    expect(second.knownSnapshotKey!(), isNot(keyA));
    final keyB = await tester.runAsync(() => second.resolveSnapshotKey!());
    expect(keyB, isNot(keyA));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
