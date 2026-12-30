import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Inflate directly into a fixed buffer. The platform zlib stream adapters
/// can accumulate the whole output before delivering it to the caller.
Uint8List inflateBounded(Uint8List bytes, int expectedSize) {
  final output = FixedOutput(expectedSize);
  Inflate(bytes, output: output);

  if (output.length != expectedSize) {
    throw const FormatException('Unexpected decompressed size.');
  }

  return output.getBytes();
}

final class FixedOutput extends OutputMemoryStream {
  FixedOutput(this.capacity) : super(size: capacity);

  final int capacity;

  void _check(int count) {
    if (count > capacity - length) {
      throw const FormatException(
        'Decompressed data exceeds the declared size.',
      );
    }
  }

  @override
  void writeByte(int value) {
    _check(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _check(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    _check(stream.length);
    super.writeStream(stream);
  }
}
