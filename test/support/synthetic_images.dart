import 'dart:io' show ZLibEncoder;
import 'dart:typed_data';

/// Synthetic images of a chosen pixel size, built in memory so tests carry no
/// binary blobs. The PNG is complete and decodable (grey, 8-bit); the JPEG,
/// WebP and GIF builders write only the header bytes a size reader looks at.

final List<int> _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc32(List<int> bytes) {
  var c = 0xffffffff;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xff] ^ (c >> 8);
  }
  return c ^ 0xffffffff;
}

List<int> _u32be(int v) => [v >> 24 & 0xff, v >> 16 & 0xff, v >> 8 & 0xff, v & 0xff];

List<int> _pngChunk(String type, List<int> data) {
  final typed = [...type.codeUnits, ...data];
  return [..._u32be(data.length), ...typed, ..._u32be(_crc32(typed))];
}

/// A valid, decodable greyscale PNG of [width] x [height] pixels.
Uint8List syntheticPng(int width, int height) {
  final raw = Uint8List((width + 1) * height); // filter byte 0 + zero pixels
  final idat = ZLibEncoder(level: 9).convert(raw);
  return Uint8List.fromList([
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, //
    ..._pngChunk('IHDR', [
      ..._u32be(width),
      ..._u32be(height),
      8, // bit depth
      0, // greyscale
      0, 0, 0,
    ]),
    ..._pngChunk('IDAT', idat),
    ..._pngChunk('IEND', const []),
  ]);
}

/// JPEG header bytes: SOI, a JFIF APP0, an EXIF-sized APP1 of [app1Bytes]
/// (real photos put large metadata before the frame header), then a SOF
/// marker ([sof], 0xC0 baseline / 0xC2 progressive) with [width] x [height].
Uint8List syntheticJpegHeader(
  int width,
  int height, {
  int sof = 0xc0,
  int app1Bytes = 4096,
}) {
  final app1Len = app1Bytes + 2;
  return Uint8List.fromList([
    0xff, 0xd8, // SOI
    0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00,
    0x00, 0x01, 0x00, 0x01, 0x00, 0x00, // APP0 JFIF
    0xff, 0xe1, app1Len >> 8 & 0xff, app1Len & 0xff, ...List.filled(app1Bytes, 0x45),
    0xff, 0xff, // fill byte before a marker is legal
    0xff, 0xdb, 0x00, 0x04, 0x00, 0x00, // tiny DQT
    0xff, sof, 0x00, 0x11, 0x08, //
    height >> 8 & 0xff, height & 0xff, width >> 8 & 0xff, width & 0xff,
    0x03, 0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01,
    0xff, 0xd9,
  ]);
}

/// GIF89a header with a logical screen of [width] x [height].
Uint8List syntheticGifHeader(int width, int height) => Uint8List.fromList([
  ...'GIF89a'.codeUnits,
  width & 0xff, width >> 8 & 0xff, height & 0xff, height >> 8 & 0xff,
  0x00, 0x00, 0x00, 0x3b,
]);

List<int> _riff(String fourcc, List<int> payload) {
  final size = 4 + 8 + payload.length;
  return [
    ...'RIFF'.codeUnits,
    size & 0xff, size >> 8 & 0xff, size >> 16 & 0xff, size >> 24 & 0xff,
    ...'WEBP'.codeUnits,
    ...fourcc.codeUnits,
    payload.length & 0xff, payload.length >> 8 & 0xff, //
    payload.length >> 16 & 0xff, payload.length >> 24 & 0xff,
    ...payload,
  ];
}

/// Lossy WebP (VP8) header of [width] x [height].
Uint8List syntheticWebpVp8Header(int width, int height) =>
    Uint8List.fromList(_riff('VP8 ', [
      0x00, 0x00, 0x00, // frame tag
      0x9d, 0x01, 0x2a, // start code
      width & 0xff, width >> 8 & 0x3f, height & 0xff, height >> 8 & 0x3f,
      0, 0,
    ]));

/// Lossless WebP (VP8L) header of [width] x [height].
Uint8List syntheticWebpVp8lHeader(int width, int height) {
  final bits = (width - 1) & 0x3fff | ((height - 1) & 0x3fff) << 14;
  return Uint8List.fromList(_riff('VP8L', [
    0x2f,
    bits & 0xff, bits >> 8 & 0xff, bits >> 16 & 0xff, bits >> 24 & 0xff,
    // Padding: a real VP8L chunk is longer than its size header, and the
    // reader wants 30 bytes in all before it trusts a WebP.
    0, 0, 0, 0, 0,
  ]));
}

/// Extended WebP (VP8X) header of [width] x [height].
Uint8List syntheticWebpVp8xHeader(int width, int height) {
  final w = width - 1;
  final h = height - 1;
  return Uint8List.fromList(_riff('VP8X', [
    0x00, 0, 0, 0, //
    w & 0xff, w >> 8 & 0xff, w >> 16 & 0xff,
    h & 0xff, h >> 8 & 0xff, h >> 16 & 0xff,
  ]));
}
