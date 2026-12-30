import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as image;

/// Keep a small, self-contained preview when the original file is removed.
Future<String?> historyThumbnail(Future<Uint8List?> Function() load) async {
  try {
    final bytes = await load();

    if (bytes == null || bytes.isEmpty) {
      return null;
    }

    if (bytes.length > 20 * 1024 * 1024) {
      return null;
    }

    return await compute(_encode, bytes);
  } catch (_) {
    // A missing or unreadable local cover should not prevent deletion.
    return null;
  }
}

String? _encode(Uint8List bytes) {
  final decoder = image.findDecoderForData(bytes);
  final info = decoder?.startDecode(bytes);
  if (info == null || info.width * info.height > 25000000) return null;
  final source = decoder!.decodeFrame(0);
  if (source == null) return null;

  final oriented = image.bakeOrientation(source);
  final scale = math.min(1.0, math.min(108 / oriented.width, 162 / oriented.height));
  final width = (oriented.width * scale).round().clamp(1, 108);
  final height = (oriented.height * scale).round().clamp(1, 162);
  final thumbnail = image.Image(width: width, height: height, numChannels: 3);
  image.compositeImage(thumbnail, image.copyResize(oriented, width: width, height: height));
  final encoded = image.encodeJpg(thumbnail, quality: 80);
  return 'data:image/jpeg;base64,${base64Encode(encoded)}';
}
