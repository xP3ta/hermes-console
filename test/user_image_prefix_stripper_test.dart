import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/utils/user_image_prefix_stripper.dart';

void main() {
  test('lifts tui_gateway single and multiple image_ref prefixes', () {
    const raw =
        '[The user attached an image: upload_3jad4r_h.jpg]\n'
        '[Examine it with the vision_analyze tool using image_url: /home/user/.hermes/images/upload_3jad4r_h.jpg]\n\n'
        '[📎 pasted-image.jpg · 24.5 KB]\n'
        'Mira este botón quedo raro no?';
    final out = liftUserImagePrefixes(raw);
    expect(out.refs, ['@image:/home/user/.hermes/images/upload_3jad4r_h.jpg']);
    expect(
      out.text,
      '[📎 pasted-image.jpg · 24.5 KB]\nMira este botón quedo raro no?',
    );

    const multi =
        '[The user attached an image: a.jpg]\n'
        '[Examine it with the vision_analyze tool using image_url: /home/u/.hermes/images/a.jpg]\n\n'
        '[The user attached an image: b.png]\n'
        '[Examine it with the vision_analyze tool using image_url: /home/u/.hermes/images/my photo.png]\n\n'
        'Compara las dos';
    final multiOut = liftUserImagePrefixes(multi);
    expect(multiOut.refs, [
      '@image:/home/u/.hermes/images/a.jpg',
      '@image:`/home/u/.hermes/images/my photo.png`',
    ]);
    expect(multiOut.text, 'Compara las dos');
  });

  test('lifts image-only turn without trailing user caption', () {
    const raw =
        '[The user attached an image: upload_only.jpg]\n'
        '[Examine it with the vision_analyze tool using image_url: /home/user/.hermes/images/upload_only.jpg]';
    final out = liftUserImagePrefixes(raw);
    expect(out.text, isEmpty);
    expect(out.refs, ['@image:/home/user/.hermes/images/upload_only.jpg']);
  });

  test('lifts hermes_cli vision description and fallback prefixes', () {
    const described =
        "[The user attached an image. Here's what it contains:\n"
        'A dark UI button with rounded corners.\n'
        'Second line of description.]\n'
        '[If you need a closer look, use vision_analyze with image_url: /home/u/.hermes/images/desc.jpg]\n\n'
        'Qué opinas?';
    final descOut = liftUserImagePrefixes(described);
    expect(descOut.refs, ['@image:/home/u/.hermes/images/desc.jpg']);
    expect(descOut.text, 'Qué opinas?');

    const unanalyzed =
        "[The user attached an image but it couldn't be analyzed. "
        'You can try examining it with vision_analyze using image_url: /home/u/.hermes/images/fail1.jpg]\n\n'
        'Mírala';
    final unOut = liftUserImagePrefixes(unanalyzed);
    expect(unOut.refs, ['@image:/home/u/.hermes/images/fail1.jpg']);
    expect(unOut.text, 'Mírala');

    const failed =
        '[The user attached an image but analysis failed (timeout). '
        'You can try examining it with vision_analyze using image_url: /home/u/.hermes/images/fail2.jpg]\n\n'
        'Otra vez';
    final failOut = liftUserImagePrefixes(failed);
    expect(failOut.refs, ['@image:/home/u/.hermes/images/fail2.jpg']);
    expect(failOut.text, 'Otra vez');
  });

  test('leaves user prose mentioning the format completely untouched', () {
    const midProse =
        'Mira lo que guarda Hermes:\n'
        '[The user attached an image: upload_x.jpg]\n'
        '[Examine it with the vision_analyze tool using image_url: /home/u/x.jpg]';
    final midOut = liftUserImagePrefixes(midProse);
    expect(midOut.refs, isEmpty);
    expect(midOut.text, midProse);

    const partial = '[The user attached an image: upload_x.jpg]\nhola';
    final partialOut = liftUserImagePrefixes(partial);
    expect(partialOut.refs, isEmpty);
    expect(partialOut.text, partial);
  });
}
