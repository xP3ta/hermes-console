/// Deterministic deduplication between structured `image_generate` tool results
/// (`_generatedImages`) and images already declared inline in an assistant
/// message (`MEDIA:` image directives or legacy `~/.hermes/cache/images/`
/// paths).
library;

import 'generated_image_service.dart';
import 'generated_media_service.dart';

/// Filters [structuredImages] down to those that should still be rendered in
/// the assistant message footer (i.e. not already rendered inline by [answer]).
///
/// Rules (deterministic; no prose heuristics):
/// 1. **Single-producer canonical `MEDIA:` delivery**: if the turn generated
///    exactly ONE structured image (`structuredImages.length == 1`) and the
///    reply text explicitly delivers exactly ONE image via `MEDIA:` (with no
///    legacy cache-path images), that `MEDIA:` directive is the agent's
///    canonical delivery of that turn's single generated image (e.g. a remote
///    `image_generate` URL saved locally to `MEDIA:/…/galaxia_obsidian.png`),
///    so the structured footer duplicate is omitted.
///    Multi-image turns (`structuredImages.length > 1` or more than one inline
///    textual image) never collapse under this rule, preserving every
///    legitimately distinct generation.
/// 2. **Exact identity match (1-to-1 consumption)**: for remaining turns, any
///    structured image whose `source` matches an inline `MEDIA:` image source
///    is omitted (1-to-1); and any `serverCache` structured image matching an
///    inline legacy cache path (by full `source`, or by `basename` when the
///    structured `source` carries no `/`) is omitted (1-to-1).
List<T> filterStructuredFooterImages<T>({
  required List<T> structuredImages,
  required String answer,
  required GeneratedImageSourceKind Function(T item) kindOf,
  required String Function(T item) sourceOf,
  required String? Function(T item) basenameOf,
}) {
  if (structuredImages.isEmpty) return const [];

  final textualMediaImageSources = <String, int>{};
  final textualLegacySources = <String, int>{};
  final textualLegacyBasenames = <String, int>{};
  var mediaImageCount = 0;
  var legacyImageCount = 0;

  for (final mediaSegment in GeneratedMediaService.parseSegments(answer)) {
    if (mediaSegment is GeneratedMediaFileSegment) {
      if (mediaSegment.reference.kind == GeneratedMediaKind.image) {
        final source = mediaSegment.reference.source;
        textualMediaImageSources[source] =
            (textualMediaImageSources[source] ?? 0) + 1;
        mediaImageCount++;
      }
      continue;
    }
    final text = (mediaSegment as GeneratedMediaTextSegment).text;
    for (final segment in GeneratedImageService.segments(
      text,
    ).whereType<ImageSegment>()) {
      textualLegacySources[segment.source] =
          (textualLegacySources[segment.source] ?? 0) + 1;
      textualLegacyBasenames[segment.basename] =
          (textualLegacyBasenames[segment.basename] ?? 0) + 1;
      legacyImageCount++;
    }
  }

  // Rule 1: single `image_generate` result + single canonical `MEDIA:` image
  // in the same turn represents the same generated image.
  if (structuredImages.length == 1 &&
      mediaImageCount == 1 &&
      legacyImageCount == 0) {
    return const [];
  }

  // Rule 2: exact 1-to-1 identity consumption against inline images.
  return structuredImages
      .where((item) {
        final source = sourceOf(item);
        final mediaRemaining = textualMediaImageSources[source] ?? 0;
        if (mediaRemaining > 0) {
          textualMediaImageSources[source] = mediaRemaining - 1;
          return false;
        }
        final basename = basenameOf(item);
        if (kindOf(item) != GeneratedImageSourceKind.serverCache ||
            basename == null) {
          return true;
        }
        if (source.contains('/')) {
          final remaining = textualLegacySources[source] ?? 0;
          if (remaining <= 0) return true;
          textualLegacySources[source] = remaining - 1;
          return false;
        }
        final remaining = textualLegacyBasenames[basename] ?? 0;
        if (remaining <= 0) return true;
        textualLegacyBasenames[basename] = remaining - 1;
        return false;
      })
      .toList(growable: false);
}
