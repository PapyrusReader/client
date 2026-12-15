import 'dart:io';

import 'package:flutter/foundation.dart';

// Opening the index already runs in the dictionary isolate. Each lookup
// sends only a compressed record block to a worker.
Future<Uint8List> inflateBlock(Uint8List bytes, {bool index = false}) async {
  if (index) {
    return _inflate(bytes);
  }

  return compute(_inflate, Uint8List.fromList(bytes), debugLabel: 'dictionary-record');
}

Uint8List _inflate(Uint8List bytes) => Uint8List.fromList(zlib.decode(bytes));
