import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:kindle_unpack/bounded_inflate.dart';

/// Check the ZIP metadata before touching compressed bytes and enforce its
/// length while decoding, even if the entry understates the real size.
Uint8List readArchiveResource(FileContent? file, int maximumBytes) {
  if (file is! ZipFile || file.flags & 1 != 0) {
    throw const FormatException('Unsupported archive resource.');
  }

  final raw = _compressedBytes(file, maximumBytes);
  final size = file.uncompressedSize;

  return switch (file.compressionMethod) {
    CompressionType.deflate => inflateBounded(raw, size),
    CompressionType.bzip2 => _decodeBzip2(raw, size),
    CompressionType.none when raw.length == size => raw,
    _ => throw const FormatException('Invalid archive resource size.'),
  };
}

Uint8List _compressedBytes(ZipFile file, int maximumBytes) {
  const compressionOverhead = 64 * 1024;

  if (file.uncompressedSize <= 0 || file.uncompressedSize > maximumBytes) {
    throw const FormatException('Unsupported archive resource size.');
  }

  if (file.compressedSize > maximumBytes + compressionOverhead) {
    throw const FormatException('Compressed archive resource is too large.');
  }

  final raw = file.getRawContent();

  if (raw.length != file.compressedSize) {
    throw const FormatException('Incomplete archive resource.');
  }

  return raw;
}

Uint8List _decodeBzip2(Uint8List raw, int size) {
  final output = FixedOutput(size);
  final decoded = BZip2Decoder().decodeStream(InputMemoryStream(raw), output);

  if (!decoded || output.length != size) {
    throw const FormatException('Invalid compressed archive resource.');
  }

  return output.getBytes();
}
