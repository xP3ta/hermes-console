// vivo-1458 · pieza 2: el razonamiento del proveedor llega en
// `reasoning_details` como JSON (bloque `native_assistant` con `thinking` y
// `signature`, o la lista de OpenRouter). Antes se pintaba el JSON crudo;
// ahora solo el texto de `thinking`, y con solo firma, nada (nunca JSON).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/utils/assistant_content.dart';

const _signature =
    'EqoBCkgIBxABGAIiQNk2f0ZxG3m4y1lX0Q8v2aW7Rk3c5yHq0FzN9pYwTj1bLxQe';

void main() {
  group('reasoning_details del proveedor', () {
    test('bloque native_assistant con thinking: solo su texto', () {
      final details = jsonEncode({
        'type': 'native_assistant',
        'content': [
          {
            'type': 'thinking',
            'thinking': 'Miro qué pinta el conector en verde.',
            'signature': _signature,
          },
          {'type': 'text', 'text': 'Miro en el código qué se pinta.'},
        ],
      });
      final text = structuredReasoningText({'reasoning_details': details});
      expect(text, 'Miro qué pinta el conector en verde.');
    });

    test('thinking vacío con firma: sin texto, nunca JSON', () {
      final details = jsonEncode([
        {
          'type': 'native_assistant',
          'content': [
            {'type': 'thinking', 'thinking': '', 'signature': _signature},
          ],
        },
      ]);
      final text = structuredReasoningText({'reasoning_details': details});
      expect(text, isEmpty);
      expect(text, isNot(contains('signature')));
    });

    test('lista de OpenRouter (reasoning.text) como cadena JSON', () {
      final text = structuredReasoningText({
        'reasoning_details': jsonEncode([
          {
            'type': 'reasoning.text',
            'text': 'Primero leo el token.',
            'signature': _signature,
            'format': 'anthropic-claude-v1',
          },
          {'type': 'reasoning.encrypted', 'data': 'b64…'},
        ]),
      });
      expect(text, 'Primero leo el token.');
    });

    test('redacted_thinking y bloques cifrados no salen', () {
      final details = jsonEncode([
        {'type': 'redacted_thinking', 'data': 'EmwKAhgB…'},
      ]);
      expect(structuredReasoningText({'reasoning_details': details}), isEmpty);
    });

    test('JSON truncado o con comillas de Python: nunca sale crudo', () {
      final full = jsonEncode([
        {'type': 'thinking', 'thinking': 'Algo', 'signature': _signature},
      ]);
      final truncated = full.substring(0, full.length - 8);
      expect(structuredReasoningText({'reasoning_details': truncated}), '');
      expect(
        structuredReasoningText({
          'reasoning_details':
              "[{'type': 'thinking', 'thinking': '', 'signature': 'Eq'}]",
        }),
        '',
      );
    });

    test('resúmenes: summary_text y summary en lista (Responses API)', () {
      final details = jsonEncode([
        {
          'type': 'reasoning',
          'summary': [
            {'type': 'summary_text', 'text': 'Resumo el plan.'},
          ],
        },
        {'type': 'summary_text', 'text': 'Y el siguiente paso.'},
      ]);
      expect(
        structuredReasoningText({'reasoning_details': details}),
        'Resumo el plan.\n\nY el siguiente paso.',
      );
    });

    test('un texto llano sigue siendo el razonamiento', () {
      expect(
        structuredReasoningText({
          'reasoning_details': '  Pienso en voz alta. ',
        }),
        'Pienso en voz alta.',
      );
    });

    test('reasoning gana a reasoning_details (precedencia de Desktop)', () {
      expect(
        structuredReasoningText({
          'reasoning': 'Canónico',
          'reasoning_details': jsonEncode([
            {'type': 'thinking', 'thinking': 'Otro'},
          ]),
        }),
        'Canónico',
      );
    });
  });
}
