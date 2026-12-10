// vivo-1458 tramo 2 · pieza 5: el propietario, «quitar las barritas de scroll del
// lateral». Fuera la columna de marcas (ChatScrubber) y su flecha ↑ en el
// chat de perfil y en el hilo; la ↓ de bajar (console-scroll-to-end) se queda.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ni ChatScrubber ni la ↑ en lib; la ↓ sigue', () {
    expect(
      File('lib/core/widgets/chat/chat_scrubber.dart').existsSync(),
      isFalse,
    );
    expect(
      File('lib/core/widgets/chat/chat_up_arrow.dart').existsSync(),
      isFalse,
    );
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.readAsStringSync();
      for (final needle in const [
        'ChatScrubber',
        'ChatUpArrow',
        "'chat-scrubber'",
        "'work-scrubber'",
        "'chat-up-arrow-layer'",
      ]) {
        if (source.contains(needle)) offenders.add('${entity.path}: $needle');
      }
    }
    expect(offenders, isEmpty);
    final capsule = File(
      'lib/core/widgets/chat/console_capsule.dart',
    ).readAsStringSync();
    expect(capsule, contains("'console-scroll-to-end'"));
  });
}
