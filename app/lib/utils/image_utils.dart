import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:image/image.dart' as image;

/// Convert image bytes to a data URI string with auto-detected MIME type.
String bytesToDataUri(Uint8List bytes) {
  final mimeType = imageMimeType(bytes);
  final base64Data = base64Encode(bytes);
  return 'data:$mimeType;base64,$base64Data';
}

/// Detect the supported image MIME type from its signature.
String imageMimeType(Uint8List bytes) {
  bool matches(List<int> signature, [int start = 0]) => _matchesSignature(bytes, signature, start);

  if (matches(const [0xff, 0xd8, 0xff])) {
    return 'image/jpeg';
  }

  if (matches(const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
    return 'image/png';
  }

  if (matches('GIF87a'.codeUnits) || matches('GIF89a'.codeUnits)) {
    return 'image/gif';
  }

  if (matches('RIFF'.codeUnits) && matches('WEBP'.codeUnits, 8)) {
    return 'image/webp';
  }

  throw const FormatException('Choose a JPEG, PNG, GIF or WebP image.');
}

bool _matchesSignature(Uint8List bytes, List<int> signature, int start) {
  final end = start + signature.length;
  return end <= bytes.length && listEquals(bytes.sublist(start, end), signature);
}

const maxCoverBytes = 5 * 1024 * 1024;

Future<void> validateCoverImage(Uint8List bytes) async {
  if (bytes.isEmpty || bytes.length > maxCoverBytes) {
    throw const FormatException('Choose an image up to 5 MB.');
  }

  final mimeType = imageMimeType(bytes);
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;

  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final (width, height) = kIsWeb ? _webDimensions(bytes, mimeType) : (descriptor.width, descriptor.height);

    if (!_validCoverDimensions(width, height)) {
      throw const FormatException('Choose a cover up to 16 megapixels and 8192 pixels per side.');
    }

    codec = await descriptor.instantiateCodec();

    if (codec.frameCount != 1) {
      throw const FormatException('Choose a still image for the cover.');
    }

    final frame = await codec.getNextFrame();
    frame.image.dispose();
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

bool _validCoverDimensions(int width, int height) {
  bool validSide(int pixels) => pixels > 0 && pixels <= 8192;

  return validSide(width) && validSide(height) && width * height <= 16000000;
}

// Flutter web cannot report encoded ImageDescriptor dimensions.
(int, int) _webDimensions(Uint8List bytes, String mimeType) {
  final image.Decoder decoder = switch (mimeType) {
    'image/jpeg' => image.JpegDecoder(),
    'image/png' => image.PngDecoder(),
    'image/gif' => image.GifDecoder(),
    'image/webp' => image.WebPDecoder(),
    _ => throw const FormatException('Unsupported image.'),
  };

  final info = decoder.startDecode(bytes);

  if (info == null) {
    throw const FormatException('Could not read the cover dimensions.');
  }

  return (info.width, info.height);
}

/// Return a filename extension matching [imageMimeType].
String imageFileExtension(Uint8List bytes) {
  return switch (imageMimeType(bytes)) {
    'image/png' => 'png',
    'image/gif' => 'gif',
    'image/webp' => 'webp',
    _ => 'jpg',
  };
}
