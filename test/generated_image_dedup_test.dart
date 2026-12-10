import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/generated_image_dedup.dart';
import 'package:hermes_android/core/services/generated_image_service.dart';

final class _FakeRef {
  const _FakeRef({required this.kind, required this.source, this.basename});

  final GeneratedImageSourceKind kind;
  final String source;
  final String? basename;
}

List<_FakeRef> _filter(List<_FakeRef> refs, String answer) =>
    filterStructuredFooterImages<_FakeRef>(
      structuredImages: refs,
      answer: answer,
      kindOf: (r) => r.kind,
      sourceOf: (r) => r.source,
      basenameOf: (r) => r.basename,
    );

void main() {
  test('omits single remote image_generate when turn delivers one local MEDIA image', () {
    const remote = _FakeRef(
      kind: GeneratedImageSourceKind.https,
      source:
          'https://v3b.fal.media/files/b/0ab512cd/aiVByaVGfPsSwVGxtCHlo_XiECKqfT.png',
    );
    final kept = _filter(
      const [remote],
      'Aquí la tienes.\n\nMEDIA:/home/user/.hermes/cache/scratch/galaxia_obsidian.png\n',
    );
    expect(kept, isEmpty);
  });

  test('keeps single remote image_generate when MEDIA is a non-image file', () {
    const remote = _FakeRef(
      kind: GeneratedImageSourceKind.https,
      source: 'https://v3b.fal.media/files/b/abc/img.png',
    );
    final kept = _filter(
      const [remote],
      'Imagen y documento:\nMEDIA:/home/user/work/report.pdf',
    );
    expect(kept, [remote]);
  });

  test('keeps single remote image_generate when answer has only markdown image', () {
    const remote = _FakeRef(
      kind: GeneratedImageSourceKind.https,
      source: 'https://v3b.fal.media/files/b/abc/gato.png',
    );
    final kept = _filter(
      const [remote],
      'Aquí tienes:\n\n![Gato](https://v3b.fal.media/files/b/abc/gato.png)',
    );
    expect(kept, [remote]);
  });

  test('keeps both structured images when two generations occur', () {
    const first = _FakeRef(
      kind: GeneratedImageSourceKind.https,
      source: 'https://v3b.fal.media/files/b/1/a.png',
    );
    const second = _FakeRef(
      kind: GeneratedImageSourceKind.https,
      source: 'https://v3b.fal.media/files/b/2/b.png',
    );
    // Neither matches the unrelated local MEDIA path: both stay.
    expect(
      _filter(
        const [first, second],
        'Dos variantes:\nMEDIA:/home/user/work/unrelated.png',
      ),
      [first, second],
    );
    // Exact URL echoed via MEDIA: removes only the echoed one.
    expect(
      _filter(
        const [first, second],
        'Primera:\nMEDIA:https://v3b.fal.media/files/b/1/a.png',
      ),
      [second],
    );
  });

  test('preserves exact basename/source 1-to-1 matching for serverCache refs', () {
    const a = _FakeRef(
      kind: GeneratedImageSourceKind.serverCache,
      source: '/home/a/.hermes/cache/images/shared.png',
      basename: 'shared.png',
    );
    const b = _FakeRef(
      kind: GeneratedImageSourceKind.serverCache,
      source: '/home/b/.hermes/cache/images/shared.png',
      basename: 'shared.png',
    );
    expect(_filter(const [a, b], 'Dos variantes sin ruta.'), [a, b]);
    expect(
      _filter(
        const [a, b],
        'Solo la primera: /home/a/.hermes/cache/images/shared.png',
      ),
      [b],
    );
  });

  test('does not double-count a MEDIA image inside cache/images', () {
    const a = _FakeRef(
      kind: GeneratedImageSourceKind.serverCache,
      source: '/home/u/.hermes/cache/images/one.png',
      basename: 'one.png',
    );
    const b = _FakeRef(
      kind: GeneratedImageSourceKind.serverCache,
      source: '/home/u/.hermes/cache/images/one.png',
      basename: 'one.png',
    );
    // One MEDIA line should only consume ONE of the two structured entries.
    expect(
      _filter(
        const [a, b],
        'MEDIA:/home/u/.hermes/cache/images/one.png',
      ),
      hasLength(1),
    );
  });
}
