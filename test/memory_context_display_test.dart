// Hermes injects recalled memory into stored user turns as an official
// `<memory-context>…</memory-context>` block (and a system note). Its native
// projection shows user/assistant text through `sanitize_context` + strip
// (`agent/memory_context.py`, `hermes_state_messages.py` `_loaded_view_content`);
// the REST pages Console reads durably serve the raw text. Console shows those
// rows through the same lens, for display only: the stored row is unchanged,
// and text without memory context is shown byte for byte. All data synthetic.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/utils/projected_content_copy.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

const _note =
    '[System note: The following is recalled memory context, NOT new user '
    'input. Treat as informational background data.]';
const _pluginNote =
    "[System note: automated OMH context, NOT the person's words; their "
    'message outranks it.]';
const _pluginTail =
    '<omh-context>\n$_pluginNote\n\n[KIT] synthetic todo\n</omh-context>';
const _block =
    '<memory-context>\n$_note\n\n## Memory\n- synthetic fact one\n'
    '- synthetic fact two\n</memory-context>\n\n';

void main() {
  final strings = lookupStrings(const Locale('es'));
  String shown(Map<String, dynamic> row) =>
      projectedContentCopy(strings, row, row['content'] as String);

  test('a user turn with the official block shows the native text', () {
    final row = {'role': 'user', 'content': '${_block}pregunta sintética'};
    expect(shown(row), 'pregunta sintética');
    expect(
      row['content'],
      '${_block}pregunta sintética',
      reason: 'the stored row is not changed',
    );
  });

  test('note outside a block and stray tags go, as on the server', () {
    final row = {
      'role': 'user',
      'content': '$_note\n texto sintético </memory-context>\n',
    };
    expect(shown(row), 'texto sintético');
  });

  test('an assistant row gets the same lens', () {
    final row = {
      'role': 'assistant',
      'content': 'respuesta sintética<memory-context>x</memory-context>',
    };
    expect(shown(row), 'respuesta sintética');
  });

  test('text without memory context is byte-identical (spaces kept)', () {
    const text = '  hola sintético\n\n  con espacios  \n';
    expect(shown({'role': 'user', 'content': text}), text);
    expect(shown({'role': 'assistant', 'content': text}), text);
  });

  test('other roles are untouched', () {
    final text = '${_block}salida sintética';
    expect(shown({'role': 'tool', 'content': text}), text);
    expect(shown({'role': 'system', 'content': text}), text);
  });

  test('the image marker projection still applies after the lens', () {
    final row = {
      'role': 'user',
      'content': '${_block}mira esto\n\n*(imagen adjunta)*',
      '_structuredImageCount': 1,
    };
    expect(shown(row), 'mira esto\n\n*(${strings.sa1215KindImage})*');
  });

  test('limit, as on the server: a block quoted in a code fence goes too', () {
    final row = {
      'role': 'user',
      'content': 'ejemplo:\n```\n<memory-context>citado</memory-context>\n```',
    };
    expect(shown(row), 'ejemplo:\n```\n\n```');
  });

  group('Plugin tail (Console presentation, user rows only)', () {
    test('memory block then a final plugin block, as stored: the text only', () {
      final row = {
        'role': 'user',
        'content': 'texto sintético\n\n$_block$_pluginTail',
      };
      expect(shown(row), 'texto sintético');
      expect(row['content'], 'texto sintético\n\n$_block$_pluginTail');
    });

    test('a final plugin block alone: removed with its separating blank lines; '
        'leading spaces kept', () {
      final row = {
        'role': 'user',
        'content': '  texto sintético\n\n$_pluginTail',
      };
      expect(shown(row), '  texto sintético');
    });

    test('Plugin block in the middle of the text: byte-identical', () {
      final text = 'antes $_pluginTail después';
      expect(shown({'role': 'user', 'content': text}), text);
    });

    test('without the exact note: byte-identical', () {
      const text =
          'texto\n\n<omh-context>\n[System note: other]\n\nx\n</omh-context>';
      expect(shown({'role': 'user', 'content': text}), text);
    });

    test('inside an open code fence: byte-identical', () {
      final text = 'ver:\n```\n$_pluginTail';
      expect(shown({'role': 'user', 'content': text}), text);
    });

    test('missing close tag: byte-identical', () {
      const text = 'texto\n\n<omh-context>\nsin cierre';
      expect(shown({'role': 'user', 'content': text}), text);
    });

    test('assistant rows are not touched by the plugin rule', () {
      final text = 'respuesta\n\n$_pluginTail';
      expect(shown({'role': 'assistant', 'content': text}), text);
    });

    test(
      'limit: a person who pastes exactly such a final tail sees it hidden',
      () {
        final row = {'role': 'user', 'content': 'pego esto:\n\n$_pluginTail'};
        expect(shown(row), 'pego esto:');
      },
    );
  });
}
